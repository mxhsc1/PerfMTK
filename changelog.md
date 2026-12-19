# Changelog

## Unreleased

- **Increased Touch Response / Max Touch Response**: replace the Gaming Mode & 480Hz toggle and the THP Smooth toggle. New `perfmtk-ext.sh` service writes the touchfeature HAL modes 0-7 and the 480Hz IC rate (Increased) or switch 10002 (Max) for the foreground app / active profile reported by `perfmtkd`, and writes them again when they change. New keys: `INCREASED_TOUCH`, `MAX_TOUCH` (profiles), `inctouch=on`, `maxtouch=on` (app profiles).
- **Boost config**: `thermalbreakboostconfig.xml` (boost frequency ceilings at hardware max, tuned for the POCO X6 Pro) is now mounted over `/vendor/etc/thermalbreakboostconfig.xml` at boot by `boostcfg-setup.sh`, the same way the PowerHook overlay is mounted. `BOOST_XML=off` in `config/ext.conf` disables it. HyperEnhanced is no longer needed; the installer tells you to uninstall it. `ro.surface_flinger.enable_frame_rate_override=true` was added to `system.prop`.
- **Network tweaks**: `NETWORK_TWEAKS` in `config/ext.conf` applies a low-latency sysctl preset in games and restores the previous values afterwards.

## v17.3

- **PowerHook Overlay (Android 14+ AIDL)**: Real-time MediaTek PowerHAL interception that prevents OEM frequency caps, thermal FPS throttling, and unwanted background interference during gaming (automatically skipped on legacy HIDL / Android 13 and older).
- **Next-Gen RenderBooster & Low-Latency Scheduling**: Modular thread routing with isolated Prime/Big/VIP cpusets and real-time GPU/display sync for faster touch response, steadier 120 FPS, and fewer micro-stutters.
- **Smart Fast Charge, Hardware Bypass & Battery Care**: Clear separation between thermal fast-charge unthrottling and true hardware battery bypass, customizable charging cut-off limit (75%–90%), and real-time battery telemetry (current, voltage, power, cycles, and health).
- **Zero-Copy Telemetry & Profile Management**: Ultra-lightweight shared-memory telemetry for PerfMTK Manager, automatic timestamped profile backups with management/deletion, and a fully device-agnostic profile generator (`perfmtk -g`).
- **Thermal, GPU & Memory Calibration**: Cooler sustained gaming temperatures, low-thrash memory presets for `<= 8 GB` RAM devices, and smoother CPU/GPU scaling with reduced frame-time jitter.
- **Expanded MediaTek Compatibility & Installer Hardening**: Dynamic multi-SoC support across Dimensity (9400/9300 All-Big, 8300/8200/9200 Tri-Cluster, 7200/7050 Dual-Cluster) and Helio G-series (G99/G96/G90T), plus safer daemon restarts, touch-immune installer prompts, and Android 14–16 OEM fixes.

### Notes

Please run `su -c perfmtk -d` and `su -c perfmtk -g` to regenerate hardware configurations and profiles.
