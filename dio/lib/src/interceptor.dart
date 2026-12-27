part of 'dio_mixin.dart';

/// The result type after handled by the interceptor.
enum InterceptorResultType {
  next,
  resolve,
  resolveCallFollowing,
  reject,
  rejectCallFollowing,
}

/// Used to pass state between interceptors.
class InterceptorState<T> {
  const InterceptorState(this.data, [this.type = InterceptorResultType.next]);

  final T data;
  final InterceptorResultType type;

  @override
  String toString() => 'InterceptorState<$T>(type: $type, data: $data)';
}

abstract class _BaseHandler {
  _BaseHandler(this._requestOptions);

  final _completer = Completer<InterceptorState>();
  void Function()? _processNextInQueue;

  /// The [Future] returned by an `async` interceptor callback, when the
  /// callback is dispatched through [_InterceptorWrapperMixin]. The public
  /// callback typedefs are `void`, so the mixin cannot return it; the queued
  /// interceptor reads it here to know when the callback has finished.
  Future<dynamic>? _callbackFuture;

  // Identifies which request a duplicate-completion error belongs to.
  final RequestOptions? _requestOptions;

  @protected
  Future<InterceptorState> get future => _completer.future;

  bool get isCompleted => _completer.isCompleted;

  void _throwIfCompleted() {
    if (_completer.isCompleted) {
      final requestOptions = _requestOptions;
      var requestDescription = '';
      if (requestOptions != null) {
        // Use the path without URL credentials, query values, or fragments.
        final path = Uri.tryParse(requestOptions.path)?.path;
        requestDescription = path == null
            ? ' (${requestOptions.method})'
            : ' (${requestOptions.method} ${path.isEmpty ? '/' : path})';
      }
      throw StateError(
        'The `handler` has already been called, '
        'make sure each handler gets called only once.'
        '$requestDescription',
      );
    }
  }
}

typedef _InterceptorCallback<T, V extends _BaseHandler> = Object? Function(
  T data,
  V handler,
);

void _observeInterceptorCallback(
  Object? result,
  _BaseHandler handler,
  void Function(Object error, StackTrace stackTrace) onError,
) {
  // Only a returned Future can be associated with this handler. Detached
  // asynchronous work remains owned by the callback's zone.
  if (result is! Future<dynamic>) {
    return;
  }

  final callbackZone = Zone.current;
  result.then<void>(
    (_) {},
    onError: (Object error, StackTrace stackTrace) {
      if (!handler.isCompleted) {
        onError(error, stackTrace);
      } else {
        callbackZone.handleUncaughtError(error, stackTrace);
      }
    },
  );
}

/// Invokes an interceptor callback dynamically so that a [Future] returned by
/// an `async` override of a `void` method is captured at runtime.
///
/// The public [Interceptor.onRequest], [Interceptor.onResponse], and
/// [Interceptor.onError] are declared `void`, but subclasses (and classes
/// that *implement* [Interceptor]) may override them with `async`, returning
/// `Future<void>`. A statically-typed call would discard that [Future]; this
/// dynamic invocation preserves it so [_observeInterceptorCallback] can
/// observe asynchronous errors.
///
/// This is a top-level function rather than a private instance method on
/// [Interceptor] so that classes using `implements Interceptor` are not broken.
/// See the [Interceptor] class docs for the dispatch contract.
Object? _invokeCallbackDynamically<T, V extends _BaseHandler>(
  void Function(T, V) callback,
  T data,
  V handler,
) {
  final dynamic dynamicCallback = callback;
  return dynamicCallback(data, handler);
}

/// The handler for interceptors to handle before the request has been sent.
class RequestInterceptorHandler extends _BaseHandler {
  RequestInterceptorHandler() : super(null);

  RequestInterceptorHandler._(RequestOptions super.requestOptions);

  /// Deliver the [requestOptions] to the next interceptor.
  ///
  /// Typically, the method should be called once interceptors done
  /// manipulating the [requestOptions].
  void next(RequestOptions requestOptions) {
    _throwIfCompleted();
    _completer.complete(InterceptorState<RequestOptions>(requestOptions));
    _processNextInQueue?.call();
  }

  /// Completes the request by resolves the [response] as the result.
  ///
  /// Invoking the method will make the rest of interceptors in the queue
  /// skipped to handle the request,
  /// unless [callFollowingResponseInterceptor] is true
  /// which delivers [InterceptorResultType.resolveCallFollowing]
  /// to the [InterceptorState].
  void resolve(
    Response response, [
    bool callFollowingResponseInterceptor = false,
  ]) {
    _throwIfCompleted();
    _completer.complete(
      InterceptorState<Response>(
        response,
        callFollowingResponseInterceptor
            ? InterceptorResultType.resolveCallFollowing
            : InterceptorResultType.resolve,
      ),
    );
    _processNextInQueue?.call();
  }

  /// Completes the request by reject with the [error] as the result.
  ///
  /// Invoking the method will make the rest of interceptors in the queue
  /// skipped to handle the request,
  /// unless [callFollowingErrorInterceptor] is true
  /// which delivers [InterceptorResultType.rejectCallFollowing]
  /// to the [InterceptorState].
  void reject(
    DioException error, [
    bool callFollowingErrorInterceptor = false,
  ]) {
    _throwIfCompleted();
    _completer.completeError(
      InterceptorState<DioException>(
        error,
        callFollowingErrorInterceptor
            ? InterceptorResultType.rejectCallFollowing
            : InterceptorResultType.reject,
      ),
      error.stackTrace,
    );
    _processNextInQueue?.call();
  }
}

/// Adds [rejectCustom] to [RequestInterceptorHandler].
///
/// It is not an instance method because classes using
/// `implements RequestInterceptorHandler` would then have to add it.
extension RequestInterceptorHandlerCustomExtension
    on RequestInterceptorHandler {
  /// Rejects the request with a [DioException.custom] wrapping [error] and
  /// signals the pipeline to rethrow [error] verbatim to the caller of the
  /// request method, preserving its runtime type.
  ///
  /// Use when you want callers to `on MyException catch (e)` directly,
  /// rather than `on DioException catch (e) { final inner = e.error; ... }`.
  /// To attach a response, a message or a stack trace, pass a
  /// [DioException.custom] to [RequestInterceptorHandler.reject] instead.
  ///
  /// [callFollowingErrorInterceptor] has the same effect as in
  /// [RequestInterceptorHandler.reject].
  ///
  /// Resolves https://github.com/cfug/dio/issues/1950.
  void rejectCustom(
    Object error,
    RequestOptions requestOptions, [
    bool callFollowingErrorInterceptor = false,
  ]) {
    reject(
      DioException.custom(error, requestOptions: requestOptions),
      callFollowingErrorInterceptor,
    );
  }
}

/// The handler for interceptors to handle after respond.
class ResponseInterceptorHandler extends _BaseHandler {
  ResponseInterceptorHandler() : super(null);

  ResponseInterceptorHandler._(RequestOptions super.requestOptions);

  /// Deliver the [response] to the next interceptor.
  ///
  /// Typically, the method should be called once interceptors done
  /// manipulating the [response].
  void next(Response response) {
    _throwIfCompleted();
    _completer.complete(
      InterceptorState<Response>(response),
    );
    _processNextInQueue?.call();
  }

  /// Completes the request by resolves the [response] as the result.
  void resolve(Response response) {
    _throwIfCompleted();
    _completer.complete(
      InterceptorState<Response>(
        response,
        InterceptorResultType.resolve,
      ),
    );
    _processNextInQueue?.call();
  }

  /// Completes the request by reject with the [error] as the result.
  ///
  /// Invoking the method will make the rest of interceptors in the queue
  /// skipped to handle the request,
  /// unless [callFollowingErrorInterceptor] is true
  /// which delivers [InterceptorResultType.rejectCallFollowing]
  /// to the [InterceptorState].
  void reject(
    DioException error, [
    bool callFollowingErrorInterceptor = false,
  ]) {
    _throwIfCompleted();
    _completer.completeError(
      InterceptorState<DioException>(
        error,
        callFollowingErrorInterceptor
            ? InterceptorResultType.rejectCallFollowing
            : InterceptorResultType.reject,
      ),
      error.stackTrace,
    );
    _processNextInQueue?.call();
  }
}

/// Adds [rejectCustom] to [ResponseInterceptorHandler].
///
/// It is not an instance method because classes using
/// `implements ResponseInterceptorHandler` would then have to add it.
extension ResponseInterceptorHandlerCustomExtension
    on ResponseInterceptorHandler {
  /// See [RequestInterceptorHandlerCustomExtension.rejectCustom].
  void rejectCustom(
    Object error,
    RequestOptions requestOptions, [
    bool callFollowingErrorInterceptor = false,
  ]) {
    reject(
      DioException.custom(error, requestOptions: requestOptions),
      callFollowingErrorInterceptor,
    );
  }
}

/// The handler for interceptors to handle error occurred during the request.
class ErrorInterceptorHandler extends _BaseHandler {
  ErrorInterceptorHandler() : super(null);

  ErrorInterceptorHandler._(RequestOptions super.requestOptions);

  /// Deliver the [error] to the next interceptor.
  ///
  /// Typically, the method should be called once interceptors done
  /// manipulating the [error].
  void next(DioException error) {
    _throwIfCompleted();
    _completer.completeError(
      InterceptorState<DioException>(error),
      error.stackTrace,
    );
    _processNextInQueue?.call();
  }

  /// Completes the request by resolves the [response] as the result.
  void resolve(Response response) {
    _throwIfCompleted();
    _completer.complete(
      InterceptorState<Response>(
        response,
        InterceptorResultType.resolve,
      ),
    );
    _processNextInQueue?.call();
  }

  /// Completes the request by reject with the [error] as the result.
  ///
  /// Invoking the method will make the rest of interceptors in the queue
  /// skipped to handle the request,
  /// unless [callFollowingErrorInterceptor] is true
  /// which delivers [InterceptorResultType.rejectCallFollowing]
  /// to the [InterceptorState].
  void reject(
    DioException error, [
    bool callFollowingErrorInterceptor = false,
  ]) {
    _throwIfCompleted();
    _completer.completeError(
      InterceptorState<DioException>(
        error,
        callFollowingErrorInterceptor
            ? InterceptorResultType.rejectCallFollowing
            : InterceptorResultType.reject,
      ),
      error.stackTrace,
    );
    _processNextInQueue?.call();
  }
}

/// Adds [rejectCustom] to [ErrorInterceptorHandler].
///
/// It is not an instance method because classes using
/// `implements ErrorInterceptorHandler` would then have to add it.
extension ErrorInterceptorHandlerCustomExtension on ErrorInterceptorHandler {
  /// See [RequestInterceptorHandlerCustomExtension.rejectCustom].
  void rejectCustom(
    Object error,
    RequestOptions requestOptions, [
    bool callFollowingErrorInterceptor = false,
  ]) {
    reject(
      DioException.custom(error, requestOptions: requestOptions),
      callFollowingErrorInterceptor,
    );
  }
}

/// [Interceptor] helps to deal with [RequestOptions], [Response],
/// and [DioException] during the lifecycle of a request
/// before it reaches users.
///
/// Interceptors are called once per request and response,
/// that means redirects aren't triggering interceptors.
///
/// Both `extends Interceptor` and `implements Interceptor` are supported.
/// The request pipeline dispatches exclusively through the public [onRequest],
/// [onResponse], and [onError] methods (via dynamic invocation to capture
/// runtime [Future]s from `async` overrides). **Do not** add private instance
/// methods to this class and call them from the pipeline — they would not be
/// inherited by classes that use `implements`, causing a [NoSuchMethodError].
///
/// See also:
///  - [InterceptorsWrapper], the helper class to create [Interceptor]s.
///  - [QueuedInterceptor], resolves interceptors as a task in the queue.
///  - [QueuedInterceptorsWrapper],
///    the helper class to create [QueuedInterceptor]s.
class Interceptor {
  /// The constructor only helps sub-classes to inherit from.
  /// Do not use it directly.
  const Interceptor();

  /// Called when the request is about to be sent.
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) {
    handler.next(options);
  }

  /// Called when the response is about to be resolved.
  void onResponse(
    Response response,
    ResponseInterceptorHandler handler,
  ) {
    handler.next(response);
  }

  /// Called when an exception was occurred during the request.
  void onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) {
    handler.next(err);
  }
}

/// The signature of [Interceptor.onRequest].
typedef InterceptorSendCallback = void Function(
  RequestOptions options,
  RequestInterceptorHandler handler,
);

/// The signature of [Interceptor.onResponse].
typedef InterceptorSuccessCallback = void Function(
  Response<dynamic> response,
  ResponseInterceptorHandler handler,
);

/// The signature of [Interceptor.onError].
typedef InterceptorErrorCallback = void Function(
  DioException error,
  ErrorInterceptorHandler handler,
);

mixin _InterceptorWrapperMixin on Interceptor {
  InterceptorSendCallback? _onRequest;
  InterceptorSuccessCallback? _onResponse;
  InterceptorErrorCallback? _onError;

  // The public callback typedefs remain void for compatibility. Invoke them
  // dynamically so an async callback still exposes its runtime Future.

  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) {
    final callback = _onRequest;
    if (callback == null) {
      handler.next(options);
      return;
    }
    final dynamic dynamicCallback = callback;
    final result = dynamicCallback(options, handler);
    handler._callbackFuture = result is Future<dynamic> ? result : null;
    _observeInterceptorCallback(
      result,
      handler,
      (error, stackTrace) => handler.reject(
        DioMixin.assureDioException(error, options, stackTrace),
        true,
      ),
    );
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    final callback = _onResponse;
    if (callback == null) {
      handler.next(response);
      return;
    }
    final dynamic dynamicCallback = callback;
    final result = dynamicCallback(response, handler);
    handler._callbackFuture = result is Future<dynamic> ? result : null;
    _observeInterceptorCallback(
      result,
      handler,
      (error, stackTrace) => handler.reject(
        DioMixin.assureDioException(
          error,
          response.requestOptions,
          stackTrace,
        ),
        true,
      ),
    );
  }

  @override
  void onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) {
    final callback = _onError;
    if (callback == null) {
      handler.next(err);
      return;
    }
    final dynamic dynamicCallback = callback;
    final result = dynamicCallback(err, handler);
    handler._callbackFuture = result is Future<dynamic> ? result : null;
    _observeInterceptorCallback(
      result,
      handler,
      (error, stackTrace) => handler.next(
        DioMixin.assureDioException(
          error,
          err.requestOptions,
          stackTrace,
        ),
      ),
    );
  }
}

/// A helper class to create interceptors in ease.
///
/// See also:
///  - [QueuedInterceptorsWrapper], creates [QueuedInterceptor]s in ease.
class InterceptorsWrapper extends Interceptor with _InterceptorWrapperMixin {
  InterceptorsWrapper({
    InterceptorSendCallback? onRequest,
    InterceptorSuccessCallback? onResponse,
    InterceptorErrorCallback? onError,
  })  : __onRequest = onRequest,
        __onResponse = onResponse,
        __onError = onError;

  @override
  InterceptorSendCallback? get _onRequest => __onRequest;
  final InterceptorSendCallback? __onRequest;

  @override
  InterceptorSuccessCallback? get _onResponse => __onResponse;
  final InterceptorSuccessCallback? __onResponse;

  @override
  InterceptorErrorCallback? get _onError => __onError;
  final InterceptorErrorCallback? __onError;
}

/// A Queue-Model list for [Interceptor]s.
///
/// Interceptors will be executed with FIFO.
class Interceptors extends ListMixin<Interceptor> {
  Interceptors({
    List<Interceptor> initialInterceptors = const <Interceptor>[],
  }) {
    addAll(initialInterceptors);
  }

  /// Define a nullable list to be capable with growable elements.
  final List<Interceptor?> _list = [const ImplyContentTypeInterceptor()];

  @override
  int get length => _list.length;

  @override
  set length(int newLength) {
    _list.length = newLength;
  }

  @override
  Interceptor operator [](int index) => _list[index]!;

  @override
  void operator []=(int index, Interceptor value) {
    if (_list.length == index) {
      _list.add(value);
    } else {
      _list[index] = value;
    }
  }

  /// The default [ImplyContentTypeInterceptor] will be removed only if
  /// [keepImplyContentTypeInterceptor] is false.
  @override
  void clear({bool keepImplyContentTypeInterceptor = true}) {
    if (keepImplyContentTypeInterceptor) {
      _list.removeWhere((e) => e is! ImplyContentTypeInterceptor);
    } else {
      super.clear();
    }
  }

  /// Remove the default imply content type interceptor.
  void removeImplyContentTypeInterceptor() {
    _list.removeWhere((e) => e is ImplyContentTypeInterceptor);
  }
}

class _InterceptorParams<T, V extends _BaseHandler> {
  const _InterceptorParams(this.data, this.handler);

  final T data;
  final V handler;
}

class _TaskQueue<T, V extends _BaseHandler> {
  final queue = Queue<_InterceptorParams<T, V>>();
  bool processing = false;
}

/// [Interceptor] in queue.
///
/// `onRequest`, `onResponse`, and `onError` are processed in separate queues
/// when running concurrent requests. These queues run in parallel,
/// new requests can be initiated before previous have been completed.
///
/// Cancelling the active request releases its queue only after its `async`
/// callback has returned, so callbacks never overlap. Observe the cancellation
/// or use a timeout instead of awaiting a future that may never complete.
class QueuedInterceptor extends Interceptor {
  final _requestQueue = _TaskQueue<RequestOptions, RequestInterceptorHandler>();
  final _responseQueue = _TaskQueue<Response, ResponseInterceptorHandler>();
  final _errorQueue = _TaskQueue<DioException, ErrorInterceptorHandler>();

  Object? _handleRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) {
    _handleQueue(
      _requestQueue,
      options,
      handler,
      (RequestOptions data, RequestInterceptorHandler h) =>
          _invokeCallbackDynamically(onRequest, data, h),
      (e, stackTrace, handler) {
        final error = DioMixin.assureDioException(e, options, stackTrace);
        handler.reject(error, true);
      },
    );
    return null;
  }

  Object? _handleResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    _handleQueue(
      _responseQueue,
      response,
      handler,
      (Response<dynamic> data, ResponseInterceptorHandler h) =>
          _invokeCallbackDynamically(onResponse, data, h),
      (e, stackTrace, handler) {
        final error = DioMixin.assureDioException(
          e,
          response.requestOptions,
          stackTrace,
        );
        handler.reject(error, true);
      },
    );
    return null;
  }

  Object? _handleError(
    DioException error,
    ErrorInterceptorHandler handler,
  ) {
    _handleQueue(
      _errorQueue,
      error,
      handler,
      (DioException data, ErrorInterceptorHandler h) =>
          _invokeCallbackDynamically(onError, data, h),
      (e, stackTrace, handler) {
        final err = DioMixin.assureDioException(
          e,
          error.requestOptions,
          stackTrace,
        );
        handler.next(err);
      },
    );
    return null;
  }

  void _handleQueue<T, V extends _BaseHandler>(
    _TaskQueue<T, V> taskQueue,
    T data,
    V handler,
    _InterceptorCallback<T, V> callback,
    void Function(Object, StackTrace, V) onError,
  ) {
    // Runs [task] as the active task and wires up how the queue advances to
    // the next task once this one is done.
    void runTask(_InterceptorParams<T, V> task) {
      // Hold the task in a clearable reference so that the `whenCancel`
      // closure registered below — which cannot be detached from the
      // [CancelToken]'s internal completer — stops pinning the request
      // payload ([RequestOptions]/[Response]/[DioException] and its handler)
      // once the queue has advanced. The closure observes `taskRef == null`
      // and then holds only a null reference, so for a [CancelToken] shared
      // across many requests (a supported usage pattern documented on
      // [CancelToken]) per-task allocations are released as each task
      // completes, instead of accumulating until the token is cancelled.
      //
      // A `WeakReference` is intentionally NOT used here: while a task is the
      // active one, this cell is its only strong reference (the queue has
      // already removed it and the pending callback captured `task.data`/
      // `task.handler`, not the wrapper). A weak reference could be collected
      // mid-flight, so a later cancellation would see a null target, skip
      // `advance()`, and never release the queue slot — reintroducing the stall
      // this guards against. The clearable cell keeps the task reachable for
      // exactly as long as it is active and releases it deterministically when
      // `advance()` runs.
      _InterceptorParams<T, V>? taskRef = task;

      // Advancing the queue must happen exactly once per task: either when the
      // handler is completed (next/resolve/reject) or when the request is
      // cancelled before the handler is ever called. `advanced` guards against
      // both paths firing for the same task.
      bool advanced = false;
      void advance() {
        if (advanced) {
          return;
        }
        advanced = true;
        taskRef = null;
        if (taskQueue.queue.isNotEmpty) {
          runTask(taskQueue.queue.removeFirst());
        } else {
          taskQueue.processing = false;
        }
      }

      task.handler._processNextInQueue = advance;

      // A cancelled request completes its request future without necessarily
      // completing the queued handler. If the active callback never calls
      // next/resolve/reject, the queue would stall forever. Releasing the slot
      // immediately on cancellation, however, lets the next callback run while
      // this one is still in flight, breaking the serial guarantee that
      // [QueuedInterceptor] provides (e.g. two token refreshes running at
      // once). Instead, release the slot only once the callback has returned:
      // either it completed the handler, or it returned without doing so after
      // observing the cancellation. `advance` is idempotent, so a normal
      // completion and the cancellation path cannot double-advance.
      bool cancelled = false;
      bool callbackCompleted = false;
      void advanceIfCancelled() {
        final ref = taskRef;
        if (cancelled &&
            callbackCompleted &&
            ref != null &&
            !ref.handler.isCompleted) {
          advance();
        }
      }

      _cancelTokenOf(task.data)?.whenCancel.then((_) {
        cancelled = true;
        advanceIfCancelled();
      });

      void onCallbackCompleted() {
        callbackCompleted = true;
        advanceIfCancelled();
      }

      try {
        final result = callback(task.data, task.handler);
        _observeInterceptorCallback(
          result,
          task.handler,
          (error, stackTrace) => onError(error, stackTrace, task.handler),
        );
        // Wait for the callback's own async body to settle before allowing the
        // queue to move on, so callbacks never overlap. Wrapper-based
        // interceptors return `void`, so their runtime [Future] is read from
        // the handler instead.
        final callbackFuture =
            result is Future<dynamic> ? result : task.handler._callbackFuture;
        if (callbackFuture != null) {
          callbackFuture
              .then<void>((_) {}, onError: (Object _, StackTrace __) {})
              .whenComplete(onCallbackCompleted);
        } else {
          onCallbackCompleted();
        }
      } catch (e, stackTrace) {
        // Handle synchronous exceptions thrown by interceptor callbacks.
        // Without this, the request would hang indefinitely because the
        // handler's completer would never be completed.
        onError(e, stackTrace, task.handler);
      }
    }

    taskQueue.queue.add(_InterceptorParams<T, V>(data, handler));
    if (!taskQueue.processing) {
      taskQueue.processing = true;
      runTask(taskQueue.queue.removeFirst());
    }
  }

  /// Extracts the [CancelToken] associated with a queued task's payload
  /// ([RequestOptions], [Response] or [DioException]), if any, so the queue
  /// can be released when the underlying request is cancelled.
  static CancelToken? _cancelTokenOf(Object? data) {
    if (data is RequestOptions) {
      return data.cancelToken;
    }
    if (data is Response) {
      return data.requestOptions.cancelToken;
    }
    if (data is DioException) {
      return data.requestOptions.cancelToken;
    }
    return null;
  }
}

/// A helper class to create [QueuedInterceptor] in ease.
///
/// See also:
///  - [InterceptorsWrapper], creates [Interceptor]s in ease.
class QueuedInterceptorsWrapper extends QueuedInterceptor
    with _InterceptorWrapperMixin {
  QueuedInterceptorsWrapper({
    InterceptorSendCallback? onRequest,
    InterceptorSuccessCallback? onResponse,
    InterceptorErrorCallback? onError,
  })  : __onRequest = onRequest,
        __onResponse = onResponse,
        __onError = onError;

  @override
  InterceptorSendCallback? get _onRequest => __onRequest;
  final InterceptorSendCallback? __onRequest;

  @override
  InterceptorSuccessCallback? get _onResponse => __onResponse;
  final InterceptorSuccessCallback? __onResponse;

  @override
  InterceptorErrorCallback? get _onError => __onError;
  final InterceptorErrorCallback? __onError;
}
