import 'package:material_ui/material_ui.dart';

/// What a transfer holds, going by the file name. Only for icons and filters:
/// the sender chose the name, so it proves nothing about the contents.
enum FileKind {
  image('Photos', Icons.image_outlined),
  video('Videos', Icons.movie_outlined),
  audio('Music', Icons.music_note_outlined),
  document('Documents', Icons.description_outlined),
  several('Several files', Icons.file_copy_outlined),
  other('Other files', Icons.insert_drive_file_outlined);

  const FileKind(this.label, this.icon);

  final String label;
  final IconData icon;

  /// [label] is a file name, or "12 files" for several.
  static FileKind of(String label) {
    if (_several.hasMatch(label)) return several;
    final dot = label.lastIndexOf('.');
    if (dot < 0) return other;
    return _byEnding[label.substring(dot + 1).toLowerCase()] ?? other;
  }

  static final _several = RegExp(r'^\d+ files$');

  static final _byEnding = {
    for (final (kind, endings) in [
      (image, 'jpg jpeg png gif webp heic heif avif bmp tif tiff svg raw dng'),
      (video, 'mp4 mkv mov avi webm m4v mpg mpeg 3gp wmv'),
      (audio, 'mp3 flac wav ogg opus m4a aac wma aiff'),
      (
        document,
        'pdf txt md doc docx odt rtf xls xlsx ods csv ppt pptx odp epub',
      ),
    ])
      for (final ending in endings.split(' ')) ending: kind,
  };
}
