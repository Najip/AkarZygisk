# AkarZygisk v0.1.0

- Works with current KernelSU (driver ioctl interface), not only the old prctl one.
- Keeps serving modules instead of crashing when root is temporarily unusable.
- Accepts Zygisk API v5 modules and the Android 17 Zygote signatures.
- Allows the module memfd under the new kernel SELinux label, so modules actually load.
- New WebUI: working/not-working status, loaded Zygisk and Zygisk Next API modules, log export, anonymous-memory option.
- Rebuilt toolchain (Gradle 9.5.1, AGP 9.2.1, SDK 36, NDK r27c).
- Release builds clear what the JNI hook step leaves in the CPU registers, so apps that look for it no longer exit on start.
