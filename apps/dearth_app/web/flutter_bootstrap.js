{{flutter_js}}
{{flutter_build_config}}

// Flutter's own bootstrap, plus where the engine finds the fonts it falls back
// to (emoji, arrows): beside the app in a build of tool/build_web.sh,
// so it starts and draws without the internet (SPEC §12.10). A plain
// `flutter run` keeps Google's copies.
_flutter.loader.load({
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}}
  },
  config: _flutter.buildConfig.useLocalCanvasKit ? { fontFallbackBaseUrl: 'fonts/' } : {}
});
