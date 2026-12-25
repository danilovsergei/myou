import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class FakeSharedPreferencesStore extends SharedPreferencesStorePlatform {
  final Map<String, Object> values;
  final bool returnFalseOnSet;
  final bool throwOnGetAll;
  final Completer<void>? getAllGate;
  final Completer<void>? getAllStarted;
  bool getAllCalled = false;

  FakeSharedPreferencesStore({
    Map<String, Object> initialValues = const {},
    this.returnFalseOnSet = false,
    this.throwOnGetAll = false,
    this.getAllGate,
    this.getAllStarted,
  }) : values = Map<String, Object>.of(initialValues);

  @override
  Future<Map<String, Object>> getAll() async {
    getAllCalled = true;
    final started = getAllStarted;
    if (started != null && !started.isCompleted) {
      started.complete();
    }
    final gate = getAllGate;
    if (gate != null) {
      await gate.future;
    }
    if (throwOnGetAll) {
      throw PlatformException(code: 'IO_ERR', message: 'disk unreadable');
    }
    return Map<String, Object>.of(values);
  }

  @override
  Future<bool> clear() async {
    if (returnFalseOnSet) return false;
    values.clear();
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    if (returnFalseOnSet) return false;
    values.remove(key);
    return true;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (returnFalseOnSet) return false;
    values[key] = value;
    return true;
  }
}

void installFakeSharedPreferencesStore(FakeSharedPreferencesStore store) {
  final previousStore = SharedPreferencesStorePlatform.instance;
  SharedPreferences.resetStatic();
  SharedPreferencesStorePlatform.instance = store;
  addTearDown(() {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = previousStore;
  });
}
