# Roadmap

## 👁️ Eye tracking (done, needs real use)

Head angle and pupils together, a five-dot calibration, "no measurement" in the dark or with company, and a check whether the camera helps at all. How it works: [architecture](architecture.md#camera). Code: [`FaceReader.swift`](../Sources/VisionService/FaceReader.swift), [`FrameStats.swift`](../Sources/VisionService/FrameStats.swift), [`Gaze.swift`](../Sources/Shared/Gaze.swift).

What stays true whatever is built:

- No image is stored or leaves the camera service. Only geometry does.
- No recognition of who is in view.
- No exact point on the screen. That would reveal what you read, and Takt does not want to know.

## Later

- [ ] A signed and notarized download (`scripts/release.sh` is ready for it).
- [ ] Usual start and report questions into the encrypted database instead of the app settings.
- [ ] Import of a JSON export, to move to another Mac.
