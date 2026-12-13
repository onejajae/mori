# Third-party sources

* [Stats v3.1.3](https://github.com/exelban/stats/tree/v3.1.3), MIT. See Stats/LICENSE. Adapted SMC/smc.swift to retain zero readings, distinguish missing key metadata from transient read failures, and restrict writes to verified single-fan targets inside the service. M5 sensor group definitions are based on Modules/Sensors/values.swift.
* [Scroll Reverser v2.1.1](https://github.com/pilotmoon/Scroll-Reverser/tree/v2.1.1), Apache 2.0. See Scroll/LICENSE and Scroll/NOTICE. The scroll event tap omits logging hooks, debug-only helpers and dependencies on the upstream app delegate. ScrollSource now checks only the trackpad type. MouseTap reverses non-trackpad scrolls with one shared wheel step. Per-device profiles and history are omitted. The original icons and app branding are not included.

The build bundles the license texts and attribution in Mori.app/Contents/Resources/Licenses.txt.
