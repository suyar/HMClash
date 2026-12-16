import 'dart:io';

import 'package:path/path.dart' as p;

const sourceRoots = ['lib'];

List<FileSystemEntity> sourceEntities() => [
  for (final root in sourceRoots) ...Directory(root).listSync(recursive: true),
];

String sourcePath(FileSystemEntity entity) =>
    p.split(p.relative(entity.path)).join('/');
