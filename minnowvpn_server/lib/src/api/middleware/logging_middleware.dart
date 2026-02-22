import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';

final _log = Logger('HTTP');

/// Default maximum request body size (5MB)
const int defaultMaxBodySize = 5 * 1024 * 1024;

/// Middleware that limits request body size to prevent DoS attacks
Middleware maxBodySize([int maxBytes = defaultMaxBodySize]) {
  return (Handler innerHandler) {
    return (Request request) async {
      final contentLengthHeader = request.headers['content-length'];
      if (contentLengthHeader != null) {
        final contentLength = int.tryParse(contentLengthHeader);
        if (contentLength != null && contentLength > maxBytes) {
          return Response(413,
              body: jsonEncode({
                'error': 'Request entity too large',
                'max_size': maxBytes,
              }),
              headers: {'content-type': 'application/json'});
        }
      }
      return innerHandler(request);
    };
  };
}

/// Middleware that logs all HTTP requests with full error details
Middleware requestLogger() {
  return (Handler innerHandler) {
    return (Request request) async {
      final stopwatch = Stopwatch()..start();

      Response response;
      try {
        response = await innerHandler(request);
      } catch (e, stackTrace) {
        stopwatch.stop();
        _log.severe(
          '${request.method} ${request.requestedUri.path} - EXCEPTION (${stopwatch.elapsedMilliseconds}ms)',
          e,
          stackTrace,
        );
        rethrow;
      }

      stopwatch.stop();

      final statusCode = response.statusCode;
      final level = statusCode >= 500
          ? Level.SEVERE
          : statusCode >= 400
              ? Level.WARNING
              : Level.INFO;

      _log.log(
        level,
        '${request.method} ${request.requestedUri.path} - $statusCode (${stopwatch.elapsedMilliseconds}ms)',
      );

      return response;
    };
  };
}
