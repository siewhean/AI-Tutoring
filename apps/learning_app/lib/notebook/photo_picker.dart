import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';

/// Where a photo for the page comes from: the photo library or the camera.
abstract interface class PhotoPicker {
  /// The picture's bytes, or null if the student cancelled.
  Future<Uint8List?> pick({required bool camera});
}

/// The iPad's own photo picker and camera. Pictures come back as JPEG, at most 2400 points on
/// their long side, so a page full of photos stays small.
class DevicePhotoPicker implements PhotoPicker {
  DevicePhotoPicker([ImagePicker? picker]) : _picker = picker ?? ImagePicker();
  final ImagePicker _picker;

  @override
  Future<Uint8List?> pick({required bool camera}) async {
    final file = await _picker.pickImage(
      source: camera ? ImageSource.camera : ImageSource.gallery,
      maxWidth: 2400,
      maxHeight: 2400,
      imageQuality: 85,
      requestFullMetadata: false,
    );
    return file?.readAsBytes();
  }
}
