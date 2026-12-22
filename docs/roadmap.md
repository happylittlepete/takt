# Roadmap

## 👁️ Eye tracking (to do, not implemented)

What exists today is a camera experiment in Labs, off by default. It takes short samples and measures head angle, face size, blinks and whether a face is there at all. "Looking away" means that the **head** turned away.

What is missing:

- [ ] Estimate a coarse gaze direction from the pupil points that Vision already returns (`VNFaceLandmarks2D.leftPupil` and `.rightPupil`): on the screen, or left, right, up or down of it.
- [ ] A short calibration: look at the centre and the four edges once per sitting position.
- [ ] Combine head angle and eyes, so that a still head with wandering eyes counts as looking away.
- [ ] Glasses, low light and a second person in view: detect them and report "no measurement" instead of a guess.
- [ ] Tests with synthetic landmarks, like the ones for the head angle.
- [ ] A check whether it helps at all. If it does not improve the match with reaction checks, it stays off.

What stays true whatever is built:

- No image is stored or leaves the camera service. Only geometry does.
- No recognition of who is in view.
- No exact point on the screen. That would reveal what you read, and Takt does not want to know.

Start in [`CameraAnalyzer.swift`](../Sources/VisionService/CameraAnalyzer.swift) and [`FrameStats.swift`](../Sources/VisionService/FrameStats.swift).

## Later

- [ ] A signed and notarized download (`scripts/release.sh` is ready for it).
- [ ] Usual start and report questions into the encrypted database instead of the app settings.
- [ ] Import of a JSON export, to move to another Mac.
