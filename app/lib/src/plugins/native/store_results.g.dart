// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'store_results.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

Map<String, dynamic> _$StoreExportResultToJson(StoreExportResult instance) =>
    <String, dynamic>{
      'apps': instance.apps.map((e) => e.toJson()).toList(),
      'count': instance.count,
    };

Map<String, dynamic> _$StoreExportAppToJson(StoreExportApp instance) =>
    <String, dynamic>{
      'app': instance.app,
      'output': instance.output,
      'sets': instance.sets.map((e) => e.toJson()).toList(),
      'error': ?instance.error,
    };

Map<String, dynamic> _$StoreExportSetToJson(StoreExportSet instance) =>
    <String, dynamic>{
      'store': instance.store,
      'deviceClass': instance.deviceClass,
      'locale': instance.locale,
      'directory': instance.directory,
      'width': instance.width,
      'height': instance.height,
      'images': instance.images,
      'failed': instance.failed,
      'framesFailed': instance.framesFailed,
      'frameFailures': instance.frameFailures,
    };

Map<String, dynamic> _$StoreOpenResultToJson(StoreOpenResult instance) =>
    <String, dynamic>{'paths': instance.paths};
