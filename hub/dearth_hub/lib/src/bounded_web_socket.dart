import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// A shelf WebSocket handler that enforces [maxPayloadLength] in dart:io's
/// frame parser (finding 8).
///
/// shelf_web_socket 3.0.0 calls `WebSocket.fromUpgradedSocket` without a
/// payload limit, leaving Dart's effectively unlimited default in place, so an
/// oversized frame is buffered before the application sees it. This mirrors
/// shelf_web_socket's handshake checks and response shapes; keep them in sync
/// with that package.
Handler boundedWebSocketHandler(
  void Function(WebSocketChannel channel) onConnection, {
  required int maxPayloadLength,
  Duration? pingInterval,
}) =>
    (Request request) {
      if (request.method != 'GET') return _notFound();
      final connection = request.headers['Connection'];
      if (connection == null) return _notFound();
      final tokens = connection.toLowerCase().split(',').map((token) => token.trim());
      if (!tokens.contains('upgrade')) return _notFound();

      final upgrade = request.headers['Upgrade'];
      if (upgrade == null) return _notFound();
      if (upgrade.toLowerCase() != 'websocket') return _notFound();

      final version = request.headers['Sec-WebSocket-Version'];
      if (version == null) return _badRequest('missing Sec-WebSocket-Version header.');
      if (version != '13') return _notFound();

      if (request.protocolVersion != '1.1') {
        return _badRequest('unexpected HTTP version "${request.protocolVersion}".');
      }

      final key = request.headers['Sec-WebSocket-Key'];
      if (key == null) return _badRequest('missing Sec-WebSocket-Key header.');

      if (!request.canHijack) {
        throw ArgumentError('boundedWebSocketHandler may only be used with a server that supports request hijacking.');
      }

      request.hijack((channel) {
        if (channel.sink is! Socket) {
          throw ArgumentError('channel.sink must be a dart:io `Socket`.');
        }
        // ignore: close_sinks -- closed by WebSocket/DeviceSession.close
        final socket = channel.sink as Socket;
        socket.add(utf8.encode('HTTP/1.1 101 Switching Protocols\r\n'
            'Upgrade: websocket\r\n'
            'Connection: Upgrade\r\n'
            'Sec-WebSocket-Accept: ${WebSocketChannel.signKey(key)}\r\n'
            '\r\n'));

        // ignore: close_sinks -- closed by DeviceSession.close
        final webSocket = WebSocket.fromUpgradedSocket(
          socket,
          serverSide: true,
          maxPayloadLength: maxPayloadLength,
        )..pingInterval = pingInterval;

        onConnection(IOWebSocketChannel(webSocket));
      });
    };

Response _notFound() => _htmlResponse(404, '404 Not Found', 'Only WebSocket connections are supported.');

Response _badRequest(String message) => _htmlResponse(400, '400 Bad Request', 'Invalid WebSocket upgrade request: $message');

Response _htmlResponse(int statusCode, String title, String message) => Response(
      statusCode,
      body: '''
      <!doctype html>
      <html>
        <head><title>$title</title></head>
        <body>
          <h1>$title</h1>
          <p>${const HtmlEscape().convert(message)}</p>
        </body>
      </html>
      ''',
      headers: {'content-type': 'text/html'},
    );
