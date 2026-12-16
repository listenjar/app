// background_downloader's records of its tasks, kept from the isolate that
// asks, for an isolate that ends before its process does: the hourly sync
// Android starts cold (schedule.dart).
//
// The package keeps them from an isolate it spawns and never ends, which
// outlives the engine that started it and holds that engine's whole heap:
// about 13 MB more of the process after every cold sync. The app's own
// isolate, there for the process's life, keeps the package's: its files are
// read and written off the UI's thread.
//
// The same files, named and written as background_downloader 9.6's
// LocalStorePersistentStorage does (its _LocalStorePersistentStorageExecutor),
// so the app's isolate and the sync's read each other's records.
import 'package:background_downloader/background_downloader.dart';
// ignore: implementation_imports
import 'package:background_downloader/src/localstore/localstore.dart';

/// Has this isolate's downloader keep its records without an isolate of its
/// own. Before anything else of this isolate reaches for the downloader.
void keepDownloadRecordsHere() => FileDownloader(persistentStorage: _Records());

/// Tells the downloader that its records are where it keeps them now. Before
/// anything else of this isolate reaches for the downloader.
///
/// Records with no version, as a new install's are, it first moves out of the
/// Documents folder, where its versions before Listenjar kept them. A Linux
/// without that folder fails there, and no download starts.
Future<void> settleDownloadRecords() async {
  final records = _Records();
  if ((await records.storedDatabaseVersion).$2 != 0) return;
  await records._db.collection(_Records._metaData).doc('metaData').set({'version': records.currentDatabaseVersion.$2});
}

final class _Records implements PersistentStorage {
  static const _taskRecords = LocalStorePersistentStorage.taskRecordsPath;
  static const _resumeData = LocalStorePersistentStorage.resumeDataPath;
  static const _pausedTasks = LocalStorePersistentStorage.pausedTasksPath;
  static const _metaData = 'backgroundDownloaderDatabase';

  static final _notInFileNames = RegExp(r'[\\/:*?"<>|]');

  final _db = Localstore.instance;

  @override
  (String, int) get currentDatabaseVersion => ('Localstore', 1);

  @override
  Future<(String, int)> get storedDatabaseVersion async {
    final metaData = await _db.collection(_metaData).doc('metaData').get();
    return ('Localstore', (metaData?['version'] as num?)?.toInt() ?? 0);
  }

  /// Nothing to migrate: the app's isolate, which scheduled the sync, did.
  @override
  Future<void> initialize() async {}

  @override
  Future<void> storeTaskRecord(TaskRecord record) => _store(_taskRecords, record.taskId, record.toJson());

  @override
  Future<TaskRecord?> retrieveTaskRecord(String taskId) async {
    final json = await _retrieve(_taskRecords, taskId);
    return json == null ? null : TaskRecord.fromJson(json);
  }

  @override
  Future<List<TaskRecord>> retrieveAllTaskRecords() async =>
      [for (final json in await _retrieveAll(_taskRecords)) TaskRecord.fromJson(json)];

  @override
  Future<void> removeTaskRecord(String? taskId) => _remove(_taskRecords, taskId);

  @override
  Future<void> storePausedTask(Task task) => _store(_pausedTasks, task.taskId, task.toJson());

  @override
  Future<Task?> retrievePausedTask(String taskId) async {
    final json = await _retrieve(_pausedTasks, taskId);
    return json == null ? null : Task.createFromJson(json);
  }

  @override
  Future<List<Task>> retrieveAllPausedTasks() async =>
      [for (final json in await _retrieveAll(_pausedTasks)) Task.createFromJson(json)];

  @override
  Future<void> removePausedTask(String? taskId) => _remove(_pausedTasks, taskId);

  @override
  Future<void> storeResumeData(ResumeData resumeData) => _store(_resumeData, resumeData.taskId, resumeData.toJson());

  @override
  Future<ResumeData?> retrieveResumeData(String taskId) async {
    final json = await _retrieve(_resumeData, taskId);
    return json == null ? null : ResumeData.fromJson(json);
  }

  @override
  Future<List<ResumeData>> retrieveAllResumeData() async =>
      [for (final json in await _retrieveAll(_resumeData)) ResumeData.fromJson(json)];

  @override
  Future<void> removeResumeData(String? taskId) => _remove(_resumeData, taskId);

  Future<void> _store(String collection, String taskId, Map<String, dynamic> json) =>
      _db.collection(collection).doc(_fileName(taskId)).set(json);

  Future<Map<String, dynamic>?> _retrieve(String collection, String taskId) =>
      _db.collection(collection).doc(_fileName(taskId)).get();

  Future<Iterable<Map<String, dynamic>>> _retrieveAll(String collection) async =>
      ((await _db.collection(collection).get()) ?? const {}).values.cast<Map<String, dynamic>>();

  /// All of [collection] without a [taskId].
  Future<void> _remove(String collection, String? taskId) async {
    if (taskId == null) {
      await _db.collection(collection).delete();
    } else {
      await _db.collection(collection).doc(_fileName(taskId)).delete();
    }
  }

  static String _fileName(String taskId) => taskId.replaceAll(_notInFileNames, '_');
}
