import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Rect, Size;
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

/// On-device face geometry: detection, pose checks and a landmark-based
/// feature vector, used for the registration signature and the mid-ride
/// re-check.
///
/// This is NOT a trained deep-learning face embedding (MobileFaceNet/FaceNet
/// etc.) — every maintained Flutter package for that either ships a model of
/// unknown/unclear provenance or needs one supplied, and bundling an
/// unverified neural network into a safety feature felt worse than not
/// having one. What this computes instead is a real, deterministic
/// fingerprint from ML Kit's own detected landmarks (normalized positions of
/// eyes/ears/cheeks/nose/mouth relative to the face box) — genuine signal,
/// fully offline, no third-party model, but lower-fidelity than a trained
/// embedding would be. That's why every mismatch still goes to an admin to
/// eyeball the two photos, rather than being treated as automatic proof.
class FaceService {
  static final FaceDetector _detector = FaceDetector(
    options: FaceDetectorOptions(
      enableLandmarks: true,
      // Eye-open probabilities for the single front capture's liveness-lite
      // check (FaceService.frontIssue). Adds no work to the other checks.
      enableClassification: true,
      performanceMode: FaceDetectorMode.accurate,
    ),
  );

  static void dispose() => _detector.close();

  /// Runs ML Kit on a captured still photo. Null if no single confident face
  /// is found — including when more than one face is in frame, since a
  /// second person defeats the point of this check.
  static Future<Face?> detectSingleFace(String imagePath) async {
    final input = InputImage.fromFilePath(imagePath);
    final faces = await _detector.processImage(input);
    if (faces.length != 1) return null;
    return faces.first;
  }

  static const double _yawTurnDeg = 18;
  static const double _straightToleranceDeg = 12;
  static const double _tiltDeg = 12;

  static bool looksStraight(Face face) {
    final yaw = face.headEulerAngleY ?? 999, pitch = face.headEulerAngleX ?? 999;
    return yaw.abs() < _straightToleranceDeg && pitch.abs() < _straightToleranceDeg;
  }

  /// True once the head has turned meaningfully to either side — direction
  /// (left/right) is deliberately not asserted here, since ML Kit's yaw sign
  /// convention isn't worth risking a mislabel over; "turned" vs "which way"
  /// only matters for display copy, not for the security check itself.
  static bool turnedToSide(Face face) => (face.headEulerAngleY ?? 0).abs() > _yawTurnDeg;

  /// Same side-turn check, but requires the opposite yaw sign from a previous
  /// capture — used to make sure "the other side" step was a real second
  /// direction, not a repeat of the first.
  static bool turnedOppositeSide(Face face, double previousYaw) {
    final yaw = face.headEulerAngleY ?? 0;
    return yaw.abs() > _yawTurnDeg && yaw.sign != previousYaw.sign;
  }

  static bool tiltedUpOrDown(Face face) => (face.headEulerAngleX ?? 0).abs() > _tiltDeg;

  /// 20-dim vector: 10 standard landmarks × (x,y), each normalized relative
  /// to the face bounding box so it's invariant to how close/far the camera
  /// was. Null if the box is degenerate.
  static List<double>? landmarkVector(Face face) {
    final box = face.boundingBox;
    if (box.width <= 0 || box.height <= 0) return null;
    const types = [
      FaceLandmarkType.leftEye, FaceLandmarkType.rightEye,
      FaceLandmarkType.leftEar, FaceLandmarkType.rightEar,
      FaceLandmarkType.leftCheek, FaceLandmarkType.rightCheek,
      FaceLandmarkType.noseBase,
      FaceLandmarkType.leftMouth, FaceLandmarkType.rightMouth, FaceLandmarkType.bottomMouth,
    ];
    final cx = box.left + box.width / 2, cy = box.top + box.height / 2;
    final vec = <double>[];
    for (final t in types) {
      final lm = face.landmarks[t];
      if (lm == null) {
        vec..add(0)..add(0);
        continue;
      }
      vec.add((lm.position.x - cx) / box.width);
      vec.add((lm.position.y - cy) / box.height);
    }
    return vec;
  }

  // ── Single front-facing capture (registration + re-verification) ────────
  //
  // One photo, looking straight at the camera, replaces the old four-pose
  // sequence (straight, one side, the other side, tilt). Liveness-lite: one
  // face only, looking straight, roughly centred and close enough, eyes open.
  // A blink would need a stream of frames; an open-eyed, frontal, centred
  // single face is what one still can show. Every mismatch still goes to an
  // admin, as before.

  /// Test hook: replaces ML Kit + the image read for [analyze].
  @visibleForTesting
  static Future<FaceShot> Function(String imagePath)? analyzerOverride;

  /// What the photo at [imagePath] shows (ML Kit, on the device).
  static Future<FaceShot> analyze(String imagePath) async {
    final o = analyzerOverride;
    if (o != null) return o(imagePath);
    final faces = await _detector.processImage(InputImage.fromFilePath(imagePath));
    final size = await _imageSize(imagePath);
    if (faces.length != 1) return FaceShot(faces: faces.length, image: size);
    final f = faces.first;
    return FaceShot(
      faces: 1,
      yaw: f.headEulerAngleY,
      pitch: f.headEulerAngleX,
      leftEyeOpen: f.leftEyeOpenProbability,
      rightEyeOpen: f.rightEyeOpenProbability,
      box: f.boundingBox,
      image: size,
      vector: landmarkVector(f),
    );
  }

  /// The photo's size as the driver held the phone (the app is portrait
  /// only, so the longer side is the height). Null if it can't be read.
  static Future<Size?> _imageSize(String path) async {
    try {
      final buf = await ui.ImmutableBuffer.fromFilePath(path);
      final d = await ui.ImageDescriptor.encoded(buf);
      final w = d.width.toDouble(), h = d.height.toDouble();
      d.dispose();
      buf.dispose();
      return Size(min(w, h), max(w, h));
    } catch (_) {
      return null;
    }
  }

  /// Eyes count as open from this ML Kit probability.
  static const double eyeOpenMin = 0.35;
  /// The face centre may sit this far (share of the width / height) from the
  /// middle of the photo.
  static const double centreToleranceX = 0.25, centreToleranceY = 0.30;
  /// The face must be at least this share of the photo's width.
  static const double minFaceWidth = 0.18;

  /// Why [s] is not a usable front-facing capture, or null when it is.
  static FrontFaceIssue? frontIssue(FaceShot s) {
    if (s.faces == 0) return FrontFaceIssue.noFace;
    if (s.faces > 1) return FrontFaceIssue.manyFaces;
    final yaw = s.yaw ?? 999, pitch = s.pitch ?? 999;
    if (yaw.abs() >= _straightToleranceDeg || pitch.abs() >= _straightToleranceDeg) return FrontFaceIssue.notStraight;
    final box = s.box, img = s.image;
    if (box != null && img != null && img.width > 0 && img.height > 0) {
      // A photo stored landscape (EXIF not applied): measure it that way.
      final landscape = box.right > img.width * 1.05 || box.left < -img.width * 0.05;
      final w = landscape ? img.height : img.width, h = landscape ? img.width : img.height;
      if (box.width < w * minFaceWidth) return FrontFaceIssue.tooFar;
      final dx = (box.center.dx - w / 2).abs() / w, dy = (box.center.dy - h / 2).abs() / h;
      if (dx > centreToleranceX || dy > centreToleranceY) return FrontFaceIssue.notCentred;
    }
    final l = s.leftEyeOpen, r = s.rightEyeOpen;
    if ((l != null && l < eyeOpenMin) || (r != null && r < eyeOpenMin)) return FrontFaceIssue.eyesClosed;
    if (s.vector == null) return FrontFaceIssue.unreadable;
    return null;
  }

  static double cosineSimilarity(List<double> a, List<double> b) {
    if (a.length != b.length || a.isEmpty) return -1;
    double dot = 0, normA = 0, normB = 0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      normA += a[i] * a[i];
      normB += b[i] * b[i];
    }
    if (normA == 0 || normB == 0) return -1;
    return dot / (sqrt(normA) * sqrt(normB));
  }
}

/// One still photo, as ML Kit saw it (FaceService.analyze).
class FaceShot {
  /// How many faces were found.
  final int faces;
  /// Head turn left/right (Y) and up/down (X), degrees.
  final double? yaw, pitch;
  /// ML Kit's 0..1 probability that each eye is open (null = not measured).
  final double? leftEyeOpen, rightEyeOpen;
  /// The face, in photo pixels.
  final Rect? box;
  /// The photo's size held upright (portrait), if it could be read.
  final Size? image;
  /// FaceService.landmarkVector of the face (the signature), if readable.
  final List<double>? vector;
  const FaceShot({
    required this.faces,
    this.yaw,
    this.pitch,
    this.leftEyeOpen,
    this.rightEyeOpen,
    this.box,
    this.image,
    this.vector,
  });
}

/// Why a photo is not a usable front-facing capture.
enum FrontFaceIssue { noFace, manyFaces, notStraight, tooFar, notCentred, eyesClosed, unreadable }
