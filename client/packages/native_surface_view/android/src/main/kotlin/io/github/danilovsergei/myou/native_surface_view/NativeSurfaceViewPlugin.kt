package io.github.danilovsergei.myou.native_surface_view

import io.flutter.embedding.engine.plugins.FlutterPlugin

class NativeSurfaceViewPlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        binding.platformViewRegistry.registerViewFactory(
            "myou_native_surface_view",
            NativeSurfaceViewFactory(binding.binaryMessenger)
        )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {}
}
