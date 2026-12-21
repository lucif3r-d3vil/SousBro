/// A cookbook as the UI shows it: the stored row plus its live recipe count and the photo of its
/// first recipe (by when it was added), used as the cover unless the user picked one.
class CookbookInfo {
  const CookbookInfo({
    required this.id,
    required this.name,
    this.emoji,
    this.coverPath,
    required this.position,
    required this.count,
    this.firstImagePath,
    this.firstImageUrl,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String? emoji;

  /// A photo the user picked (a file in the image store), or null for the automatic cover.
  final String? coverPath;
  final int position;

  /// Recipes in it that aren't deleted.
  final int count;
  final String? firstImagePath;
  final String? firstImageUrl;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// The cover to show: the picked photo, else the first recipe's photo or image.
  ({String? path, String? url}) get cover =>
      coverPath != null ? (path: coverPath, url: null) : (path: firstImagePath, url: firstImageUrl);
}

/// Picked cover photos are named `cover-<uuid>.<ext>` in the image store, so unused ones can be
/// told apart from recipe photos and cleaned up.
const coverPrefix = 'cover-';
