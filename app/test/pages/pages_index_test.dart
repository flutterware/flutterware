import 'package:flutterware/plugins.dart';
import 'package:flutterware_app/src/pages/pages_index.dart';
import 'package:test/test.dart';

void main() {
  test('a sample needs an id and a path, the rest is optional', () {
    var index = PagesIndex.parse('''
{"samples": [
  {"id": "site/home", "name": "Home", "group": "Site", "path": "/site/home"},
  {"id": "email/welcome", "path": "/email/welcome", "subject": "Hi",
   "text": "Hello", "viewports": [{"name": "email", "width": 600, "height": 800}]}
]}''');
    var [home, email] = index.samples;
    expect(home.label, 'Site · Home');
    expect(home.viewports, isNull);
    expect(email.label, 'email/welcome');
    expect(email.subject, 'Hi');
    expect(email.viewports, [PageViewport('email', width: 600, height: 800)]);
  });

  for (var (body, message) in [
    ('<html>', 'is not JSON.'),
    ('{"pages": []}', 'has no "samples" list.'),
    ('{"samples": [{"path": "/a"}]}', 'sample 0 has no "id".'),
    (
      '{"samples": [{"id": "a", "path": "a"}]}',
      '"a" has no "path" starting with "/".',
    ),
    (
      '{"samples": [{"id": "a@b", "path": "/a"}]}',
      '"a@b": an id cannot contain "@".',
    ),
    (
      '{"samples": [{"id": "a", "path": "/a"}, {"id": "a", "path": "/b"}]}',
      '"a" is listed twice.',
    ),
    (
      '{"samples": [{"id": "a", "path": "/a", "viewports": [{"name": "x"}]}]}',
      '"a" has a viewport that is not {"name", "width", "height"}.',
    ),
  ]) {
    test('refused: $message', () {
      expect(
        () => PagesIndex.parse(body),
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message', message),
        ),
      );
    });
  }
}
