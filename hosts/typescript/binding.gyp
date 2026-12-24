{
  "targets": [
    {
      "target_name": "swift_bridgegen",
      "sources": ["native/addon.c"],
      "defines": ["NAPI_VERSION=8"],
      "xcode_settings": { "MACOSX_DEPLOYMENT_TARGET": "13.0" }
    }
  ]
}
