import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../auth.dart';
import 'http_utils.dart';

/// Registers `/api/admin/` routes: every handler runs behind [requireAdmin],
/// so a new route can't ship without the check. Handlers take the request,
/// and the path's one parameter when it has one.
class AdminRouter {
  AdminRouter(this._router, this._auth);
  final Router _router;
  final HubAuth _auth;

  void get(String route, Function handler) => _add('GET', route, handler);
  void post(String route, Function handler) => _add('POST', route, handler);
  void put(String route, Function handler) => _add('PUT', route, handler);
  void delete(String route, Function handler) => _add('DELETE', route, handler);

  void _add(String verb, String route, Function handler) => _router.add(verb, route, switch (handler) {
        final Future<Response> Function(Request) h => (Request req) async {
            await requireAdmin(req, _auth);
            return h(req);
          },
        final Future<Response> Function(Request, String) h => (Request req, String param) async {
            await requireAdmin(req, _auth);
            return h(req, param);
          },
        _ => throw ArgumentError.value(handler, 'handler', '$verb $route: expected a handler taking a request and at most one parameter'),
      });
}
