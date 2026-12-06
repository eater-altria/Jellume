import 'dart:io';

import 'package:flutter/foundation.dart';

bool get isAppleTv => !kIsWeb && Platform.operatingSystem == 'tvos';
