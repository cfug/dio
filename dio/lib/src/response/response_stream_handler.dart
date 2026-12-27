import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../adapter.dart';
import '../dio_exception.dart';
import '../options.dart';

/// An internal helper which handles functionality
/// common to all adapters. This function ensures that
/// all resources are closed when the request is finished
/// or cancelled.
///
/// - [options.receiveTimeout] between received chunks
///   (suspended while the consumer is paused)
/// - [options.onReceiveProgress] progress for received chunks
/// - [cancelFuture] (or [options.cancelToken]) for cancellation while receiving
/// - [onDone] when the consumer has finished or cancelled the returned stream
Stream<Uint8List> handleResponseStream(
  RequestOptions options,
  ResponseBody response, {
  Future<DioException>? cancelFuture,
  void Function()? onDone,
  @visibleForTesting void Function()? onReceiveTimeoutWatchCancelled,
}) {
  final source = response.stream;
  late StreamSubscription<List<int>> responseSubscription;
  final responseSink = StreamController<Uint8List>();
  if (onDone != null) {
    responseSink.done.whenComplete(onDone);
  }

  late int totalLength;
  int receivedLength = 0;
  if (options.onReceiveProgress != null) {
    totalLength = response.contentLength;
  }

  final receiveTimeout = options.receiveTimeout ?? Duration.zero;
  final receiveStopwatch = Stopwatch();
  Timer? receiveTimer;

  void stopWatchReceiveTimeout() {
    onReceiveTimeoutWatchCancelled?.call();
    receiveTimer?.cancel();
    receiveTimer = null;
    receiveStopwatch
      ..stop()
      ..reset();
  }

  void watchReceiveTimeout() {
    if (receiveTimeout <= Duration.zero) {
      return;
    }
    // Not calling `stopWatchReceiveTimeout` to follow the semantic:
    // Watching the new receive timeout does not indicate the watch
    // has been cancelled.
    receiveTimer?.cancel();
    receiveStopwatch
      ..reset()
      ..start();
    receiveTimer = Timer(receiveTimeout, () {
      stopWatchReceiveTimeout();
      response.close();
      responseSubscription.cancel();
      responseSink.addErrorAndClose(
        DioException.receiveTimeout(
          timeout: receiveTimeout,
          requestOptions: options,
        ),
      );
    });
  }

  responseSink.onPause = () {
    // The pause propagates to the source, so no chunk can arrive to
    // restart the watch. A consumer that is not reading is not a
    // stalled source.
    stopWatchReceiveTimeout();
    responseSubscription.pause();
  };
  responseSink.onResume = () {
    watchReceiveTimeout();
    responseSubscription.resume();
  };
  responseSink.onCancel = () {
    // Dio already started cleanup. Do not delay terminal errors behind it.
    // The subscription is also cancelled after the done event.
    if (responseSink.isClosed) {
      return null;
    }
    stopWatchReceiveTimeout();
    response.close();
    responseSink.close();
    return responseSubscription.cancel();
  };

  // Also start watching before the first chunk to cover the gap between
  // headers and body (see onData below for per-chunk reset).
  watchReceiveTimeout();

  responseSubscription = source.listen(
    (data) {
      watchReceiveTimeout();
      // Always true if the receive timeout was not set.
      if (receiveStopwatch.elapsed <= receiveTimeout) {
        responseSink.add(data);
        options.onReceiveProgress?.call(
          receivedLength += data.length,
          totalLength,
        );
      }
    },
    onError: (error, stackTrace) {
      stopWatchReceiveTimeout();
      responseSink.addErrorAndClose(error, stackTrace);
    },
    onDone: () {
      stopWatchReceiveTimeout();
      responseSubscription.cancel();
      responseSink.close();
    },
    cancelOnError: true,
  );

  (cancelFuture ?? options.cancelToken?.whenCancel)?.then((error) {
    // Released already by a timeout, an error, or the consumer.
    if (responseSink.isClosed) {
      return;
    }
    stopWatchReceiveTimeout();
    // Close the response stream upon a cancellation.
    response.close();
    responseSubscription.cancel();
    responseSink.addErrorAndClose(error);
  });
  return responseSink.stream;
}

extension on StreamController<Uint8List> {
  void addErrorAndClose(Object error, [StackTrace? stackTrace]) {
    if (!isClosed) {
      addError(error, stackTrace);
      close();
    }
  }
}
