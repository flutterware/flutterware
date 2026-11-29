import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';

/// The home page's headline, which the comparison tests change.
const headline = 'Fresh coffee, every morning';

/// Every sample, its HTML, and the stylesheet the pages load from [web].
Handler pagesHandler({required Directory web}) => (request) {
  switch (request.url.path) {
    case 'index.json':
      return _json({
        'samples': [
          {
            'id': 'site/home',
            'name': 'Home',
            'group': 'Site',
            'path': '/site/home',
          },
          {
            'id': 'site/about',
            'name': 'About',
            'group': 'Site',
            'path': '/site/about',
          },
          {
            'id': 'site/broken',
            'name': 'Broken',
            'group': 'Site',
            'path': '/site/broken',
          },
          {
            'id': 'email/welcome',
            'name': 'Welcome',
            'group': 'Emails',
            'path': '/email/welcome',
            'subject': 'Welcome to the shop',
            'text': 'Hello,\nYour account is ready.',
            'viewports': [
              {'name': 'email', 'width': 600, 'height': 800},
            ],
          },
        ],
      });
    case 'site/home':
      return _page('Home', '''
<h1>$headline</h1>
<p class="card">Order ahead and pick it up on your way.</p>
<a href="/site/about">About us</a>''');
    case 'site/about':
      return _page('About', '''
<h1>About us</h1>
<p>A small roaster on the corner since 1998.</p>''');
    case 'site/broken':
      return Response.internalServerError(body: 'The menu is unavailable.');
    case 'email/welcome':
      return _page('Welcome', '''
<h1>Welcome to the shop</h1>
<p>Hello,</p>
<p>Your account is ready.</p>''');
    case 'style.css':
      var file = File('${web.path}/style.css');
      return Response.ok(
        file.readAsStringSync(),
        headers: {'content-type': 'text/css'},
      );
  }
  return Response.notFound('No sample at /${request.url.path}.');
};

Response _json(Object body) => Response.ok(
  jsonEncode(body),
  headers: {'content-type': 'application/json'},
);

Response _page(String title, String body) => Response.ok(
  '''
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>$title</title>
<link rel="stylesheet" href="/style.css">
</head>
<body>
$body
</body>
</html>''',
  headers: {'content-type': 'text/html; charset=utf-8'},
);
