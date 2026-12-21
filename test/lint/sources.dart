import 'dart:io';

import 'package:path/path.dart' as p;

const sourceRoots = ['lib'];
const uiSourceRoots = [...sourceRoots, 'plugins/prism_ui/lib'];

List<FileSystemEntity> sourceEntities([List<String> roots = sourceRoots]) => [
  for (final root in roots) ...Directory(root).listSync(recursive: true),
];

String sourcePath(FileSystemEntity entity) =>
    p.split(p.relative(entity.path)).join('/');
