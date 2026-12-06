// Compiled for the Web by cooperative_task_web_compile_test.dart; the shared task interface must not need dart:ffi.
import 'package:pdfrx_engine/pdfrx_engine.dart';

class _Task extends BackgroundWorkerTask<int> {
  _Task(this.value, int? _);
  final int value;

  @override
  bool run() => true;

  @override
  int get result => value;

  @override
  void dispose() {}
}

Future<int> run(int value) async {
  final backend = PdfrxEntryFunctions.instance;
  if (backend is PdfrxCooperativeTaskRunner) {
    return (backend as PdfrxCooperativeTaskRunner).computeCooperativeTask(
      _Task.new,
      value,
      priority: BackgroundWorkerPriority.low,
    );
  }
  return backend.compute((value) => value, value);
}

void main() => run(1);
