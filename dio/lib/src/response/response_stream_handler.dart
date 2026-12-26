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
/// - [options.cancelToken] for cancellation while receiving
Stream<Uint8List> handleResponseStream(
  RequestOptions options,
  ResponseBody response, {
  @visibleForTesting void Function()? onReceiveTimeoutWatchCancelled,
}) {
  final source = response.stream;
  late StreamSubscription<List<int>> responseSubscription;
  final responseSink = StreamController<Uint8List>();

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
    // The subscription is also cancelled after the done event,
    // when everything is released already.
    if (responseSink.isClosed) {
      return;
    }
    // The watch is stopped while paused, so a consumer cancelling without
    // resuming (e.g. `break` in `await for`) can no longer rely on the
    // receive timeout to release the source.
    stopWatchReceiveTimeout();
    response.close();
    responseSubscription.cancel();
    responseSink.close();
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

  options.cancelToken?.whenCancel.whenComplete(() {
    // Released already by a timeout, an error, or the consumer.
    if (responseSink.isClosed) {
      return;
    }
    stopWatchReceiveTimeout();
    // Close the response stream upon a cancellation.
    response.close();
    responseSubscription.cancel();
    responseSink.addErrorAndClose(options.cancelToken!.cancelError!);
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
