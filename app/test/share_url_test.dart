import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/import/share_url.dart';

void main() {
  // Same cases as the Python server's tests/test_video.py.
  group('detectVideoPlatform', () {
    const cases = {
      'https://www.youtube.com/shorts/abcDEF12345': VideoPlatform.youtube,
      'https://youtube.com/watch?v=abcDEF12345': VideoPlatform.youtube,
      'https://m.youtube.com/watch?v=abcDEF12345': VideoPlatform.youtube,
      'https://youtu.be/abcDEF12345': VideoPlatform.youtube,
      'https://www.instagram.com/reel/C0dEreel/': VideoPlatform.instagram,
      'https://www.instagram.com/reels/C0dEreel/': VideoPlatform.instagram,
      'https://www.instagram.com/p/C0dEpost/': VideoPlatform.instagram,
      'https://www.tiktok.com/@cook/video/7312345678901234567': VideoPlatform.tiktok,
      'https://vm.tiktok.com/ZMabc123/': VideoPlatform.tiktok,
      'https://www.facebook.com/watch/?v=123': VideoPlatform.facebook,
      'https://www.facebook.com/cookpage/videos/123/': VideoPlatform.facebook,
      'https://www.facebook.com/reel/123': VideoPlatform.facebook,
      'https://fb.watch/abc123/': VideoPlatform.facebook,
      'https://www.pantrypage.example/red-lentil-soup/': null,
      'https://www.youtube.com/@testkitchendemo': null,
      'https://www.instagram.com/demo.kitchen/': null,
      'https://notyoutube.com/watch?v=x': null,
      'ftp://youtube.com/watch?v=x': null,
    };
    cases.forEach((url, platform) => test(url, () => expect(detectVideoPlatform(url), platform)));
  });

  group('cleanShareUrl', () {
    const cases = {
      'https://www.instagram.com/reel/C0dEreel/?igsh=MWZ4dWx0bXQ5&utm_source=ig_web':
          'https://www.instagram.com/reel/C0dEreel/',
      'https://www.tiktok.com/@cook/video/7312345678901234567?_r=1&_t=8abc&avpt=1':
          'https://www.tiktok.com/@cook/video/7312345678901234567',
      'https://youtu.be/abcDEF12345?si=XyZ123&t=42': 'https://youtu.be/abcDEF12345?t=42',
      'https://www.youtube.com/watch?v=abcDEF12345&feature=share&utm_medium=x&pp=ygU':
          'https://www.youtube.com/watch?v=abcDEF12345',
      'https://www.youtube.com/shorts/abcDEF12345?si=XyZ#comments': 'https://www.youtube.com/shorts/abcDEF12345',
      'https://www.facebook.com/watch/?v=123': 'https://www.facebook.com/watch/?v=123',
      // New on the device: common trackers are dropped from every link, other params stay.
      'https://www.pantrypage.example/red-lentil-soup/?utm_source=pin': 'https://www.pantrypage.example/red-lentil-soup/',
      'https://blog.example/dal?fbclid=abc&page=2&utm_campaign=x#recipe': 'https://blog.example/dal?page=2#recipe',
      'https://blog.example/dal': 'https://blog.example/dal',
      '  https://blog.example/dal?q=a%20b  ': 'https://blog.example/dal?q=a%20b',
    };
    cases.forEach((url, clean) => test(url, () => expect(cleanShareUrl(url), clean)));
  });
}
