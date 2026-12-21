import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'cookbook.dart';
import 'db/database.dart';

/// Recipe photos the user picked, kept as files in app storage (never in the DB). The DB stores
/// only the file name (`image_path`), so the folder can move without breaking rows.
class ImageStore {
  ImageStore(this.dir);
  final Directory dir;

  static Future<ImageStore> open() async =>
      ImageStore(Directory('${(await getApplicationDocumentsDirectory()).path}/recipe_images'));

  File file(String name) => File('${dir.path}/$name');

  /// Copies a picked file in and returns its new name ([prefix] + uuid, e.g. [coverPrefix]).
  Future<String> add(String sourcePath, {String prefix = ''}) async {
    await dir.create(recursive: true);
    final dot = sourcePath.lastIndexOf('.');
    final ext = dot > sourcePath.lastIndexOf('/') ? sourcePath.substring(dot).toLowerCase() : '.jpg';
    final name = '$prefix${const Uuid().v4()}$ext';
    await File(sourcePath).copy(file(name).path);
    return name;
  }

  /// A separate copy for a duplicated recipe, so deleting one never breaks the other.
  Future<String?> copy(String name) async {
    final src = file(name);
    if (!await src.exists()) return null;
    return add(src.path);
  }

  Future<void> delete(String? name) async {
    if (name == null || name.isEmpty) return;
    final f = file(name);
    if (await f.exists()) await f.delete();
  }
}

/// How long a deleted recipe stays restorable before it's purged for good.
const tombstoneTtl = Duration(days: 30);

/// Run on app start: hard-delete recipes deleted more than [tombstoneTtl] ago, and their photos.
Future<int> purgeTombstones(AppDatabase db, ImageStore images, {DateTime? now}) async {
  final cutoff = (now ?? DateTime.now()).toUtc().subtract(tombstoneTtl);
  final files = await db.purgeDeleted(cutoff);
  for (final name in files) {
    await images.delete(name);
  }
  await _deleteUnusedCovers(db, images);
  return files.length;
}

/// Picked cookbook covers that no cookbook uses any more (deleted cookbook, changed cover).
Future<void> _deleteUnusedCovers(AppDatabase db, ImageStore images) async {
  if (!await images.dir.exists()) return;
  final used = await db.coverPaths();
  await for (final f in images.dir.list()) {
    final name = f.uri.pathSegments.last;
    if (f is File && name.startsWith(coverPrefix) && !used.contains(name)) await f.delete();
  }
}
