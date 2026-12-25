// JystAudio
//
// Audio capture and call-detection module for Jyst.
//
// Scope (see docs/SPEC.md §5, §6):
//   - Core Audio Taps for system/app audio (Lane B)
//   - AVAudioEngine microphone input (Lane A)
//   - Native Zoom/Teams call detection via power assertions
//   - Silence detection for dual auto-stop
//   - Per-channel TCC health monitoring
//   - AirPods/Bluetooth output-aware mic defaulting
//
// Intentionally empty: real types land with the first feature.
