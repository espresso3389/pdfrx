//
// A small implementation of a Web Worker that uses pdfium.wasm to render PDF files.
//

/**
 * PDFium WASM module imports
 */
const Pdfium = {
  /**
   * @param {WebAssembly.Exports} wasmExports
   */
  initWith: function (wasmExports) {
    Pdfium.wasmExports = wasmExports;
    Pdfium.memory = Pdfium.wasmExports.memory;
    Pdfium.wasmTable = Pdfium.wasmExports['__indirect_function_table'];
    Pdfium.stackSave = Pdfium.wasmExports['emscripten_stack_get_current'];
    Pdfium.stackRestore = Pdfium.wasmExports['_emscripten_stack_restore'];
    Pdfium.setThrew = Pdfium.wasmExports['setThrew'];
    Pdfium.__emscripten_stack_alloc = wasmExports['_emscripten_stack_alloc'];
    // Workaround for a chromium/8244 pdfium.wasm bug where document loading writes
    // two bytes (0x53, 0xfc) to address 0x800..0x801, clobbering the "\0Opt\0"
    // string literal in .rodata and breaking FPDFAnnot_GetOptionCount().
    const mem = new Uint8Array(Pdfium.memory.buffer, 0x800, 5);
    Pdfium._needsOptRodataGuard =
      mem[0] === 0x00 && mem[1] === 0x4f && mem[2] === 0x70 && mem[3] === 0x74 && mem[4] === 0x00;
  },

  /**
   * Restores the "\0Opt\0" .rodata bytes at 0x800..0x801 if clobbered by chromium/8244 pdfium.wasm.
   */
  restoreOptRodataGuard: function () {
    if (!Pdfium._needsOptRodataGuard) return;
    const mem = new Uint8Array(Pdfium.memory.buffer, 0x800, 2);
    if (mem[0] !== 0x00 || mem[1] !== 0x4f) {
      mem[0] = 0x00;
      mem[1] = 0x4f;
    }
  },

  /**
   * @type {WebAssembly.Exports}
   */
  wasmExports: null,
  /**
   * @type {WebAssembly.Memory}
   */
  memory: null,
  /**
   * @type {WebAssembly.Table}
   */
  wasmTable: null,
  /**
   * @type {WebAssembly.Table}
   */
  wasmTableMirror: [],
  /**
   * @type {WeakMap<Function, number>}
   */
  functionsInTableMap: null,
  /**
   * @type {number[]}
   */
  freeTableIndexes: [],
  /**
   * @type {function():number}
   */
  stackSave: null,
  /**
   * @type {function(number):void}
   */
  stackRestore: null,
  /**
   * @type {function(number, number):void}
   */
  setThrew: null,
  /**
   * @type {function(number):number}
   */
  __emscripten_stack_alloc: null,

  /**
   * Invoke a function from the WASM table
   * @param {number} index Function index
   * @param {function(function())} func Function to call
   * @returns {*} Result of the function
   */
  invokeFunc: function (index, func) {
    const sp = Pdfium.stackSave();
    try {
      return func(Pdfium.wasmTable.get(index));
    } catch (e) {
      Pdfium.stackRestore(sp);
      if (e !== e + 0) throw e;
      Pdfium.setThrew(1, 0);
    }
  },

  getCFunc: (ident) => Pdfium.wasmExports['_' + ident],
  writeArrayToMemory: (array, buffer) => HEAP8.set(array, buffer),
  stackAlloc: (sz) => Pdfium.__emscripten_stack_alloc(sz),
  stringToUTF8OnStack: (str) => {
    const size = StringUtils.lengthBytesUTF8(str) + 1;
    const ret = Pdfium.stackAlloc(size);
    StringUtils.stringToUtf8Bytes(str, ret);
    return ret;
  },
  ccall: (ident, returnType, argTypes, args, opts) => {
    const toC = {
      string: (str) => {
        let ret = 0;
        if (str !== null && str !== undefined && str !== 0) {
          ret = Pdfium.stringToUTF8OnStack(str);
        }
        return ret;
      },
      array: (arr) => {
        const ret = Pdfium.stackAlloc(arr.length);
        Pdfium.writeArrayToMemory(arr, ret);
        return ret;
      },
    };
    function convertReturnValue(ret) {
      if (returnType === 'string') return UTF8ToString(ret);
      if (returnType === 'boolean') return Boolean(ret);
      return ret;
    }
    const func = Pdfium.getCFunc(ident);
    const cArgs = [];
    let stack = 0;
    if (args) {
      for (let i = 0; i < args.length; i++) {
        const converter = toC[argTypes[i]];
        if (converter) {
          if (stack === 0) stack = Pdfium.stackSave();
          cArgs[i] = converter(args[i]);
        } else {
          cArgs[i] = args[i];
        }
      }
    }
    let ret = func(...cArgs);
    function onDone(ret) {
      if (stack !== 0) Pdfium.stackRestore(stack);
      return convertReturnValue(ret);
    }
    ret = onDone(ret);
    return ret;
  },
  cwrap: (ident, returnType, argTypes, opts) => {
    const numericArgs = !argTypes || argTypes.every((type) => type === 'number' || type === 'boolean');
    const numericRet = returnType !== 'string';
    if (numericRet && numericArgs && !opts) {
      return Pdfium.getCFunc(ident);
    }
    return (...args) => Pdfium.ccall(ident, returnType, argTypes, args, opts);
  },
  uleb128Encode: (n, target) => {
    if (n < 128) {
      target.push(n);
    } else {
      target.push(n % 128 | 128, n >> 7);
    }
  },
  sigToWasmTypes: (sig) => {
    const typeNames = {
      i: 'i32',
      j: 'i64',
      f: 'f32',
      d: 'f64',
      e: 'externref',
      p: 'i32',
    };
    const type = {
      parameters: [],
      results: sig[0] == 'v' ? [] : [typeNames[sig[0]]],
    };
    for (let i = 1; i < sig.length; ++i) {
      type.parameters.push(typeNames[sig[i]]);
    }
    return type;
  },
  generateFuncType: (sig, target) => {
    const sigRet = sig.slice(0, 1);
    const sigParam = sig.slice(1);
    const typeCodes = { i: 127, p: 127, j: 126, f: 125, d: 124, e: 111 };
    target.push(96);
    Pdfium.uleb128Encode(sigParam.length, target);
    for (let i = 0; i < sigParam.length; ++i) {
      target.push(typeCodes[sigParam[i]]);
    }
    if (sigRet == 'v') {
      target.push(0);
    } else {
      target.push(1, typeCodes[sigRet]);
    }
  },
  convertJsFunctionToWasm: (func, sig) => {
    if (typeof WebAssembly.Function == 'function') {
      return new WebAssembly.Function(Pdfium.sigToWasmTypes(sig), func);
    }
    const typeSectionBody = [1];
    Pdfium.generateFuncType(sig, typeSectionBody);
    const bytes = [0, 97, 115, 109, 1, 0, 0, 0, 1];
    Pdfium.uleb128Encode(typeSectionBody.length, bytes);
    bytes.push(...typeSectionBody);
    bytes.push(2, 7, 1, 1, 101, 1, 102, 0, 0, 7, 5, 1, 1, 102, 0, 0);
    const module = new WebAssembly.Module(new Uint8Array(bytes));
    const instance = new WebAssembly.Instance(module, { e: { f: func } });
    const wrappedFunc = instance.exports['f'];
    return wrappedFunc;
  },
  updateTableMap: (offset, count) => {
    if (Pdfium.functionsInTableMap) {
      for (let i = offset; i < offset + count; i++) {
        const item = Pdfium.wasmTable.get(i);
        if (item) {
          Pdfium.functionsInTableMap.set(item, i);
        }
      }
    }
  },
  getFunctionAddress: (func) => {
    if (!Pdfium.functionsInTableMap) {
      Pdfium.functionsInTableMap = new WeakMap();
      Pdfium.updateTableMap(0, Pdfium.wasmTable.length);
    }
    return Pdfium.functionsInTableMap.get(func) || 0;
  },
  getEmptyTableSlot: () => {
    if (Pdfium.freeTableIndexes.length) return Pdfium.freeTableIndexes.pop();
    try {
      Pdfium.wasmTable.grow(1);
    } catch (err) {
      if (!(err instanceof RangeError)) {
        throw err;
      }
      throw 'Unable to grow wasm table. Set ALLOW_TABLE_GROWTH.';
    }
    return Pdfium.wasmTable.length - 1;
  },
  /**
   * @param {function} func Function to add
   * @param {string} sig Signature of the function
   * @return {number} Function index in the table
   */
  addFunction: (func, sig) => {
    const rtn = Pdfium.getFunctionAddress(func);
    if (rtn) {
      return rtn;
    }
    const ret = Pdfium.getEmptyTableSlot();
    try {
      Pdfium.wasmTable.set(ret, func);
    } catch (err) {
      if (!(err instanceof TypeError)) {
        throw err;
      }
      const wrapped = Pdfium.convertJsFunctionToWasm(func, sig);
      Pdfium.wasmTable.set(ret, wrapped);
    }
    Pdfium.functionsInTableMap.set(func, ret);
    return ret;
  },
  removeFunction: (index) => {
    Pdfium.functionsInTableMap.delete(Pdfium.wasmTable.get(index));
    Pdfium.wasmTable.set(index, null);
    Pdfium.freeTableIndexes.push(index);
  },
};

/**
 * @typedef {Object} FileContext Defines I/O functions for a file
 * @property {number} size File size
 * @property {function(FileDescriptorContext, Uint8Array):number} read read(context, data)
 * @property {function(FileDescriptorContext):void|undefined} close close(context)
 * @property {function(FileDescriptorContext, Uint8Array):number|undefined} write write(context, data)
 * @property {function(FileDescriptorContext):number|undefined} sync sync(context)
 */

/**
 * @typedef {Object} FileDescriptorContext Defines I/O functions for a file descriptor
 * @property {number} size File size
 * @property {function(FileDescriptorContext, Uint8Array):number} read read(context, data)
 * @property {function(FileDescriptorContext):void|undefined} close close(context)
 * @property {function(FileDescriptorContext, Uint8Array):number|undefined} write write(context, data)
 * @property {function(FileDescriptorContext):number|undefined} sync sync(context)
 * @property {string} fileName
 * @property {number} fd
 * @property {number} flags
 * @property {number} mode
 * @property {number} dirfd
 * @property {number} position Current position
 */

/**
 * @typedef {Object} DirectoryContext Defines I/O functions for a directory file descriptor
 * @property {string[]} entries Directory entries (For directories, the name should be terminated with /)
 */

/**
 * @typedef {Object} DirectoryFileDescriptorContext Defines I/O functions for a directory file descriptor
 * @property {string[]} entries Directory entries (For directories, the name should be terminated with /)
 * @property {string} fileName
 * @property {number} fd
 * @property {number} dirfd
 * @property {number} position Current entry index
 */

/**
 * Emulate file system for PDFium
 */
class FileSystemEmulator {
  constructor() {
    /**
     * Filename to I/O functions/data
     * @type {Object<string, FileContext|DirectoryContext>}
     */
    this.fn2context = {};
    /**
     * File descriptor to I/O functions/data
     * @type {Object<number, FileDescriptorContext|DirectoryFileDescriptorContext>}
     */
    this.fd2context = {};
    /**
     * Last assigned file descriptor
     * @type {number}
     */
    this.fdAssignedLast = 1000;
  }

  /**
   * Register file
   * @param {string} fn Filename
   * @param {FileContext|DirectoryContext} context I/O functions/data
   */
  registerFile(fn, context) {
    this.fn2context[fn] = context;
  }

  /**
   * Register file with ArrayBuffer
   * @param {string} fn Filename
   * @param {ArrayBuffer} data File data
   */
  registerFileWithData(fn, data) {
    data = data.buffer != null ? data.buffer : data;
    this.registerFile(fn, {
      size: data.byteLength,
      read: function (context, buffer) {
        try {
          const size = Math.min(buffer.byteLength, data.byteLength - context.position);
          const array = new Uint8Array(data, context.position, size);
          buffer.set(array);
          context.position += array.byteLength;
          return array.length;
        } catch (err) {
          console.error(`read error: ${_error(err)}`);
          return 0;
        }
      },
    });
  }

  /**
   * Unregister file/directory context
   * @param {string} fn Filename
   */
  unregisterFile(fn) {
    delete this.fn2context[fn];
  }

  /**
   * Open a file
   * @param {number} dirfd Directory file descriptor
   * @param {number} fileNamePtr Pointer to buffer that contains filename
   * @param {number} flags File open flags
   * @param {number} mode File open mode
   * @returns {number} File descriptor
   */
  openFile(dirfd, fileNamePtr, flags, mode) {
    const fn = StringUtils.utf8BytesToString(new Uint8Array(Pdfium.memory.buffer, fileNamePtr, 2048));
    const funcs = this.fn2context[fn];
    if (funcs) {
      const fd = ++this.fdAssignedLast;
      this.fd2context[fd] = { ...funcs, fd, flags, mode, dirfd, position: 0 };
      return fd;
    }
    console.error(`openFile: not found: ${dirfd}/${fn}`);
    return -1;
  }

  /**
   * Close a file
   * @param {number} fd File descriptor
   */
  closeFile(fd) {
    const context = this.fd2context[fd];
    context.close?.call(context);
    delete this.fd2context[fd];
    return 0;
  }

  /**
   * Seek to a position in a file
   * @param {number} fd File descriptor
   * @returns {number} New offset
   */
  seek(fd) {
    let offset, whence, newOffset;
    if (arguments.length == 4) {
      // (fd: number, offset: BigInt, whence: number, newOffset: number)
      offset = Number(arguments[1]); // BigInt to Number
      whence = arguments[2];
      newOffset = arguments[3];
    } else if (arguments.length == 5) {
      // (fd: number, offset_low: number, offset_high: number, whence: number, newOffset: number)
      offset = arguments[1]; // offset_low; offset_high is ignored
      whence = arguments[3];
      newOffset = arguments[4];
    } else {
      throw new Error(`seek: invalid arguments count: ${arguments.length}`);
    }

    const context = this.fd2context[fd];
    switch (whence) {
      case 0: // SEEK_SET
        context.position = offset;
        break;
      case 1: // SEEK_CUR
        context.position += offset;
        break;
      case 2: // SEEK_END
        context.position = context.size + offset;
        break;
    }
    const offsetLowHigh = new Uint32Array(Pdfium.memory.buffer, newOffset, 2);
    offsetLowHigh[0] = context.position;
    offsetLowHigh[1] = 0;
    return 0;
  }

  /**
   * fd__write
   * @param {num} fd
   * @param {num} iovs
   * @param {num} iovs_len
   * @param {num} ret_ptr
   */
  write(fd, iovs, iovs_len, ret_ptr) {
    const context = this.fd2context[fd];
    let total = 0;
    for (let i = 0; i < iovs_len; i++) {
      const iov = new Int32Array(Pdfium.memory.buffer, iovs + i * 8, 2);
      const ptr = iov[0];
      const len = iov[1];
      const written = context.write(context, new Uint8Array(Pdfium.memory.buffer, ptr, len));
      total += written;
      if (written < len) break;
    }
    const bytes_written = new Uint32Array(Pdfium.memory.buffer, ret_ptr, 1);
    bytes_written[0] = written;
    return 0;
  }

  /**
   * fd_read
   * @param {num} fd
   * @param {num} iovs
   * @param {num} iovs_len
   * @param {num} ret_ptr
   */
  read(fd, iovs, iovs_len, ret_ptr) {
    /** @type {FileDescriptorContext} */
    const context = this.fd2context[fd];
    let total = 0;
    for (let i = 0; i < iovs_len; i++) {
      const iov = new Int32Array(Pdfium.memory.buffer, iovs + i * 8, 2);
      const ptr = iov[0];
      const len = iov[1];
      const read = context.read(context, new Uint8Array(Pdfium.memory.buffer, ptr, len));
      total += read;
      if (read < len) break;
    }
    const bytes_read = new Uint32Array(Pdfium.memory.buffer, ret_ptr, 1);
    bytes_read[0] = total;
    return 0;
  }

  sync(fd) {
    const context = this.fd2context[fd];
    return context.sync(context);
  }

  /**
   * __syscall_fstat64
   * @param {num} fd
   * @param {num} statbuf
   * @returns {num}
   */
  fstat(fd, statbuf) {
    const context = this.fd2context[fd];
    const buffer = new Int32Array(Pdfium.memory.buffer, statbuf, 92);
    buffer[6] = context.size; // st_size
    buffer[7] = 0;
    return 0;
  }

  /**
   * __syscall_stat64
   * @param {num} pathnamePtr
   * @param {num} statbuf
   * @returns {num}
   */
  stat64(pathnamePtr, statbuf) {
    const fn = StringUtils.utf8BytesToString(new Uint8Array(Pdfium.memory.buffer, pathnamePtr, 2048));
    const funcs = this.fn2context[fn];
    if (funcs) {
      const buffer = new Int32Array(Pdfium.memory.buffer, statbuf, 92);
      buffer[6] = funcs.size; // st_size
      buffer[7] = 0;
      return 0;
    }
    return -1;
  }

  /**
   * __syscall_getdents64
   * @param {num} fd
   * @param {num} dirp struct linux_dirent64
   * @param {num} count
   * @returns {num}
   */
  getdents64(fd, dirp, count) {
    /** @type {DirectoryFileDescriptorContext} */
    const context = this.fd2context[fd];
    const entries = context.entries;
    if (entries == null) return -1; // not a directory
    context.getdents_position = context.getdents_position || 0;
    let written = 0;
    const DT_REG = 8,
      DT_DIR = 4;
    _memset(dirp, 0, count);
    for (; context.position < entries.length; context.position++) {
      const i = context.position;
      let d_type, d_name;
      if (entries[i].endsWith('/')) {
        d_type = DT_DIR;
        d_name = entries[i].substring(0, entries[i].length - 1);
      } else {
        d_type = DT_REG;
        d_name = entries[i];
      }
      const d_nameLength = StringUtils.lengthBytesUTF8(d_name) + 1;
      const size = 8 + 8 + 2 + 1 + d_nameLength;
      if (written + size > count) break;

      const buffer = new Uint8Array(Pdfium.memory.buffer, dirp + written, size);
      // d_off
      const d_off = written + size;
      buffer[8] = d_off & 255;
      buffer[9] = (d_off >> 8) & 255;
      buffer[10] = (d_off >> 16) & 255;
      buffer[11] = (d_off >> 24) & 255;
      // d_reclen
      buffer[16] = size & 255;
      buffer[17] = (size >> 8) & 255;
      // d_type
      buffer[18] = d_type;
      // d_name
      StringUtils.stringToUtf8Bytes(d_name, new Uint8Array(Pdfium.memory.buffer, dirp + written + 19, d_nameLength));
      written = d_off;
    }
    return written;
  }
}

function _error(e) {
  return e.stack ? e.stack.toString() : e.toString();
}

function _notImplemented(name) {
  throw new Error(`${name} is not implemented`);
}

const fileSystem = new FileSystemEmulator();

const emEnv = {
  __assert_fail: function (condition, filename, line, func) {
    throw new Error(`Assertion failed: ${condition} at ${filename}:${line} (${func})`);
  },
  _emscripten_memcpy_js: function (dest, src, num) {
    new Uint8Array(Pdfium.memory.buffer).copyWithin(dest, src, src + num);
  },
  __syscall_openat: fileSystem.openFile.bind(fileSystem),
  __syscall_fstat64: fileSystem.fstat.bind(fileSystem),
  __syscall_ftruncate64: function (fd, zero, zero2, zero3) {
    _notImplemented('__syscall_ftruncate64');
  },
  __syscall_stat64: fileSystem.stat64.bind(fileSystem),
  __syscall_newfstatat: function (dirfd, pathnamePtr, statbuf, flags) {
    _notImplemented('__syscall_newfstatat');
  },
  __syscall_lstat64: function (pathnamePtr, statbuf) {
    _notImplemented('__syscall_lstat64');
  },
  __syscall_fcntl64: function (fd, cmd, arg) {
    _notImplemented('__syscall_fcntl64');
  },
  __syscall_ioctl: function (fd, request, arg) {
    _notImplemented('__syscall_ioctl');
  },
  __syscall_getdents64: fileSystem.getdents64.bind(fileSystem),
  __syscall_unlinkat: function (dirfd, pathnamePtr, flags) {
    _notImplemented('__syscall_unlinkat');
  },
  __syscall_rmdir: function (pathnamePtr) {
    _notImplemented('__syscall_rmdir');
  },
  _abort_js: function (what) {
    throw new Error(what);
  },
  _emscripten_throw_longjmp: function () {
    throw Infinity;
  },
  _gmtime_js: function (timeLow, timeHigh, tmPtr) {
    const time = (timeLow >>> 0) + timeHigh * 0x100000000;
    const date = new Date(time * 1000);
    const tm = new Int32Array(Pdfium.memory.buffer, tmPtr, 9);
    tm[0] = date.getUTCSeconds();
    tm[1] = date.getUTCMinutes();
    tm[2] = date.getUTCHours();
    tm[3] = date.getUTCDate();
    tm[4] = date.getUTCMonth();
    tm[5] = date.getUTCFullYear() - 1900;
    tm[6] = date.getUTCDay();
    tm[7] = 0; // dst
    tm[8] = 0; // gmtoff
  },
  _mmap_js: function (len, prot, flags, fd, offset_low, offset_high, allocated, addr) {
    _notImplemented('_mmap_js');
  },
  _munmap_js: function (addr, len, prot, flags, fd, offset_low, offset_high) {
    _notImplemented('_munmap_js');
  },
  _localtime_js: function (timeLow, timeHigh, tmPtr) {
    const time = (timeLow >>> 0) + timeHigh * 0x100000000;
    const date = new Date(time * 1000);
    const tm = new Int32Array(Pdfium.memory.buffer, tmPtr, 9);
    tm[0] = date.getSeconds();
    tm[1] = date.getMinutes();
    tm[2] = date.getHours();
    tm[3] = date.getDate();
    tm[4] = date.getMonth();
    tm[5] = date.getFullYear() - 1900;
    tm[6] = date.getDay();
    tm[7] = 0; // dst
    tm[8] = 0; // gmtoff
  },
  _tzset_js: function () {},
  emscripten_date_now: function () {
    return Date.now();
  },
  emscripten_err: function () {
    _notImplemented('emscripten_err');
  },
  emscripten_errn: function () {
    _notImplemented('emscripten_errn');
  },
  emscripten_resize_heap: function (requestedSizeInBytes) {
    requestedSizeInBytes >>>= 0; // size_t arrives as a signed i32
    const pageSize = 65536;
    const maxPageCount = 32768; // 2 GiB, the maximum declared by pdfium.wasm
    if (requestedSizeInBytes > maxPageCount * pageSize) {
      console.error(
        `emscripten_resize_heap: Cannot enlarge memory, asked for ${requestedSizeInBytes} bytes but limit is ${maxPageCount * pageSize}`
      );
      return false;
    }

    const oldPageCount = Pdfium.memory.buffer.byteLength / pageSize;
    const requestedPageCount = Math.ceil(requestedSizeInBytes / pageSize);
    // Grow by 1.5x, capped at the maximum: an uncapped step throws once the heap passes 2/3 of it.
    // If the larger step cannot be reserved, fall back to exactly the requested size.
    const steppedPageCount = Math.min(Math.max(Math.floor(oldPageCount * 1.5), requestedPageCount), maxPageCount);
    let error;
    for (const newPageCount of new Set([steppedPageCount, requestedPageCount])) {
      try {
        Pdfium.memory.grow(newPageCount - oldPageCount);
        console.log(`emscripten_resize_heap: ${oldPageCount} => ${newPageCount}`);
        return true;
      } catch (e) {
        error = e;
      }
    }
    console.error(`emscripten_resize_heap: Failed to resize heap: ${_error(error)}`);
    return false;
  },
  exit: function (status) {
    _notImplemented('exit');
  },
  invoke_ii: function (index, a) {
    return Pdfium.invokeFunc(index, function (func) {
      return func(a);
    });
  },
  invoke_iii: function (index, a, b) {
    return Pdfium.invokeFunc(index, function (func) {
      return func(a, b);
    });
  },
  invoke_iiii: function (index, a, b, c) {
    return Pdfium.invokeFunc(index, function (func) {
      return func(a, b, c);
    });
  },
  invoke_iiiii: function (index, a, b, c, d) {
    return Pdfium.invokeFunc(index, function (func) {
      return func(a, b, c, d);
    });
  },
  invoke_iiiiiii: function (index, a, b, c, d, e, f) {
    return Pdfium.invokeFunc(index, function (func) {
      return func(a, b, c, d, e, f);
    });
  },
  invoke_v: function (index) {
    return Pdfium.invokeFunc(index, function (func) {
      func();
    });
  },
  invoke_vi: function (index, a) {
    Pdfium.invokeFunc(index, function (func) {
      func(a);
    });
  },
  invoke_vii: function (index, a, b) {
    Pdfium.invokeFunc(index, function (func) {
      func(a, b);
    });
  },
  invoke_viii: function (index, a, b, c) {
    Pdfium.invokeFunc(index, function (func) {
      func(a, b, c);
    });
  },
  invoke_viiii: function (index, a, b, c, d) {
    Pdfium.invokeFunc(index, function (func) {
      func(a, b, c, d);
    });
  },
  print: function (text) {
    console.log(text);
  },
  printErr: function (text) {
    console.error(text);
  },
};

const wasi = {
  proc_exit: function (code) {
    _notImplemented('proc_exit');
  },
  environ_sizes_get: function (environCount, environBufSize) {
    _notImplemented('environ_sizes_get');
  },
  environ_get: function (environ, environBuf) {
    _notImplemented('environ_get');
  },
  fd_close: fileSystem.closeFile.bind(fileSystem),
  fd_seek: fileSystem.seek.bind(fileSystem),
  fd_write: fileSystem.write.bind(fileSystem),
  fd_read: fileSystem.read.bind(fileSystem),
  fd_sync: fileSystem.sync.bind(fileSystem),
};

/**
 * @param {{url: string, password: string|undefined, useProgressiveLoading: boolean|undefined, headers: Object.<string, string>|undefined, withCredentials: boolean|undefined, progressCallbackId: number|undefined, preferRangeAccess: boolean|undefined}} params
 */
async function loadDocumentFromUrl(params) {
  const url = params.url;
  const password = params.password || '';
  const useProgressiveLoading = params.useProgressiveLoading || false;
  const headers = params.headers || {};
  const withCredentials = params.withCredentials || false;
  const progressCallbackId = params.progressCallbackId;
  const preferRangeAccess = params.preferRangeAccess || false;

  if (preferRangeAccess) {
    const result = await loadDocumentFromUrlWithRangeAccess({
      url,
      password,
      useProgressiveLoading,
      headers,
      withCredentials,
      progressCallbackId,
    });
    if (result) return result;
  }

  const response = await fetch(url, {
    headers: headers,
    mode: 'cors',
    credentials: withCredentials ? 'include' : 'same-origin',
    redirect: 'follow',
  });
  const contentLength = parseInt(response.headers.get('content-length') || '0', 10);

  // If we have progress callback and a valid content length, use streaming
  if (progressCallbackId && contentLength > 0 && response.body) {
    const reader = response.body.getReader();
    const chunks = [];
    let receivedLength = 0;

    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      chunks.push(value);
      receivedLength += value.length;

      // Send progress callback
      invokeCallback(progressCallbackId, receivedLength, contentLength);
    }

    // Combine chunks into single ArrayBuffer
    const data = new Uint8Array(receivedLength);
    let position = 0;
    for (const chunk of chunks) {
      data.set(chunk, position);
      position += chunk.length;
    }

    return loadDocumentFromData({
      data: data.buffer,
      password,
      useProgressiveLoading,
    });
  } else {
    // No progress callback or content-length, just get the data directly
    return loadDocumentFromData({
      data: await response.arrayBuffer(),
      password,
      useProgressiveLoading,
    });
  }
}

/**
 * @typedef {{offset: number, end: number}} ByteRange
 */

const PDF_RANGE_DOWNLOAD_BLOCK_SIZE = 64 * 1024;

class PdfSparseRangeIndex {
  constructor() { this.root = null; this.seed = 0x9e3779b9; }
  get length() { return this._size(this.root); }
  _size(node) { return node?.size ?? 0; }
  _update(node) {
    node.size = 1 + this._size(node.left) + this._size(node.right);
    return node;
  }
  _split(node, offset) {
    if (!node) return [null, null];
    if (node.value.offset < offset) {
      const [left, right] = this._split(node.right, offset);
      node.right = left;
      return [this._update(node), right];
    }
    const [left, right] = this._split(node.left, offset);
    node.left = right;
    return [left, this._update(node)];
  }
  _merge(left, right) {
    if (!left || !right) return left ?? right;
    if (left.priority < right.priority) {
      left.right = this._merge(left.right, right);
      return this._update(left);
    }
    right.left = this._merge(left, right.left);
    return this._update(right);
  }
  _last(node) {
    while (node?.right) node = node.right;
    return node;
  }
  add(offset, end) {
    this.lookup = null;
    let [left, right] = this._split(this.root, offset);
    const previous = this._last(left);
    if (previous && previous.value.end >= offset) {
      offset = previous.value.offset;
      end = Math.max(end, previous.value.end);
      [left] = this._split(left, offset);
    }
    const [overlapping, remainder] = this._split(right, end + 1);
    if (overlapping) end = Math.max(end, this._last(overlapping).value.end);
    this.seed ^= this.seed << 13;
    this.seed ^= this.seed >>> 17;
    this.seed ^= this.seed << 5;
    const node = { value: { offset, end }, priority: this.seed >>> 0, size: 1, left: null, right: null };
    this.root = this._merge(this._merge(left, node), remainder);
  }
  floorIndex(offset) {
    let node = this.root, before = 0, result = -1;
    while (node) {
      if (node.value.offset <= offset) {
        result = before + this._size(node.left);
        before = result + 1;
        node = node.right;
      } else node = node.left;
    }
    return result;
  }
  find(offset) {
    const cached = this.lookup;
    if (cached && offset >= cached.range.offset && offset < cached.until) return cached.range;
    let node = this.root, range, until = Infinity;
    while (node) {
      if (node.value.offset <= offset) {
        range = node.value;
        node = node.right;
      } else {
        until = node.value.offset;
        node = node.left;
      }
    }
    this.lookup = range ? { range, until } : null;
    return range;
  }
  at(index) {
    let node = this.root;
    while (node && index >= 0) {
      const left = this._size(node.left);
      if (index === left) return node.value;
      if (index < left) node = node.left;
      else { index -= left + 1; node = node.right; }
    }
    return undefined;
  }
  *[Symbol.iterator]() {
    const stack = [];
    let node = this.root;
    while (node || stack.length) {
      while (node) { stack.push(node); node = node.left; }
      node = stack.pop();
      yield node.value;
      node = node.right;
    }
  }
}

class PdfRangeFileSizeError extends Error {
  constructor(message, options) {
    super(message, options);
    this.name = 'PdfRangeFileSizeError';
  }
}

class PdfRangeCache {
  /**
   * @param {string} url
   * @param {Object.<string, string>} headers
   * @param {boolean} withCredentials
   * @param {number|undefined} progressCallbackId
   */
  constructor(url, headers, withCredentials, progressCallbackId) {
    this.url = url;
    this.headers = headers;
    this.withCredentials = withCredentials;
    this.progressCallbackId = progressCallbackId;
    this.fileSize = 0;
    /** @type {PdfSparseRangeIndex} */
    this.ranges = new PdfSparseRangeIndex();
    /**
     * Nonoverlapping payloads sorted by offset.
     * @type {{offset: number, data: Uint8Array}[]}
     */
    this.chunks = [];
    /** @type {ArrayBuffer|null} */
    this.fullData = null;
    this.bytesCached = 0;
    // Count owned backing buffers separately from the logical range coverage.
    this.payloadBytes = 0;
    /** @type {Set<ArrayBuffer>} */
    this.payloadBuffers = new Set();
    this.hasCompleteResponse = false;
    /** @type {Set<{offset: number, end: number, promise: Promise<boolean>}>} */
    this.pendingDownloads = new Set();
    this.nextUnhintedBlockOffset = 0;
    this.abortController = new AbortController();
  }

  throwIfCancelled() {
    if (this.abortController.signal.aborted) throw new Error('PDF range loading was cancelled');
  }

  cancel() {
    this.abortController.abort();
  }

  dispose() {
    this.cancel();
    this.chunks = [];
    this.ranges = new PdfSparseRangeIndex();
    this.fullData = null;
    this.bytesCached = 0;
    this.payloadBytes = 0;
    this.payloadBuffers.clear();
    this.pendingDownloads.clear();
    this.progressCallbackId = undefined;
  }

  // Settle locally even when a custom fetch implementation ignores AbortSignal.
  _wait(promise) {
    const signal = this.abortController.signal;
    return new Promise((resolve, reject) => {
      const cancelled = () => reject(new Error('PDF range loading was cancelled'));
      if (signal.aborted) cancelled();
      else signal.addEventListener('abort', cancelled, { once: true });
      Promise.resolve(promise).then(
        (value) => { signal.removeEventListener('abort', cancelled); resolve(value); },
        (error) => { signal.removeEventListener('abort', cancelled); reject(error); },
      );
    });
  }

  /**
   * @param {number} offset
   * @param {number} size
   * @returns {ByteRange|null}
   */
  blockAlignedRange(offset, size) {
    if (offset < 0 || size <= 0) return null;
    if (this.fileSize > 0 && offset >= this.fileSize) return null;

    const end = offset + size;
    const alignedOffset = Math.floor(offset / PDF_RANGE_DOWNLOAD_BLOCK_SIZE) * PDF_RANGE_DOWNLOAD_BLOCK_SIZE;
    let alignedEnd = Math.ceil(end / PDF_RANGE_DOWNLOAD_BLOCK_SIZE) * PDF_RANGE_DOWNLOAD_BLOCK_SIZE;
    if (this.fileSize > 0) {
      alignedEnd = Math.min(alignedEnd, this.fileSize);
    }
    if (alignedEnd <= alignedOffset) return null;

    return { offset: alignedOffset, end: alignedEnd };
  }

  get fetchCredentials() {
    return this.withCredentials ? 'include' : 'same-origin';
  }

  async ensureFileSize() {
    this.throwIfCancelled();
    if (this.hasCompleteResponse || this.fileSize > 0) return this.fileSize;
    let response;
    try {
      response = await this._wait(fetch(this.url, {
        signal: this.abortController.signal,
        method: 'HEAD',
        headers: this.headers,
        mode: 'cors',
        credentials: this.fetchCredentials,
        redirect: 'follow',
      }));
    } catch (error) {
      this.throwIfCancelled();
      if (error?.name === 'AbortError') throw error;
      throw new PdfRangeFileSizeError(
        `Failed to get PDF file size: ${error?.message || error}`,
        { cause: error },
      );
    }
    this.throwIfCancelled();
    // A concurrent body may have established the size while HEAD was pending.
    // In particular, a complete response is authoritative even after handoff.
    if (this.hasCompleteResponse || this.fileSize > 0) return this.fileSize;
    if (!response.ok) {
      throw new PdfRangeFileSizeError(`Failed to get PDF file size: ${response.status} ${response.statusText}`);
    }
    const contentLength = parseInt(response.headers.get('content-length') || '0', 10);
    if (!(contentLength > 0)) {
      throw new PdfRangeFileSizeError('Failed to get PDF file size from Content-Length');
    }
    this.fileSize = contentLength;
    return this.fileSize;
  }

  /**
   * @param {number} offset
   * @param {number} size
   * @returns {boolean}
   */
  isDataAvailable(offset, size) {
    if (size <= 0) return true;
    const range = this.ranges.find(offset);
    return range !== undefined && offset + size <= range.end;
  }

  /**
   * Find the last entry starting at or before offset in a sorted range index.
   * @param {{offset: number}[]} ranges
   * @param {number} offset
   * @returns {number} -1 if offset precedes the first entry.
   */
  _findRangeIndex(ranges, offset) {
    if (ranges instanceof PdfSparseRangeIndex) return ranges.floorIndex(offset);
    let low = 0;
    let high = ranges.length;
    while (low < high) {
      const middle = low + ((high - low) >>> 1);
      if (ranges[middle].offset <= offset) low = middle + 1;
      else high = middle;
    }
    return low - 1;
  }

  /**
   * @param {number} offset
   * @param {number} size
   * @returns {ByteRange[]}
   */
  missingRanges(offset, size) {
    if (size <= 0) return [];
    const end = offset + size;
    let position = offset;
    /** @type {ByteRange[]} */
    const missing = [];

    for (let i = Math.max(0, this._findRangeIndex(this.ranges, offset)); i < this.ranges.length; i++) {
      const range = this.ranges.at(i);
      if (range.end <= position) continue;
      if (range.offset >= end) break;
      if (position < range.offset) {
        missing.push({ offset: position, end: Math.min(range.offset, end) });
      }
      position = Math.max(position, range.end);
      if (position >= end) break;
    }

    if (position < end) {
      missing.push({ offset: position, end });
    }
    return missing;
  }

  /**
   * @returns {Promise<ByteRange|null>}
   */
  async nextUnhintedBlock() {
    await this.ensureFileSize();
    this.throwIfCancelled();

    const tailOffset = Math.floor((this.fileSize - 1) / PDF_RANGE_DOWNLOAD_BLOCK_SIZE) * PDF_RANGE_DOWNLOAD_BLOCK_SIZE;
    if (!this.isDataAvailable(tailOffset, this.fileSize - tailOffset)) {
      return { offset: tailOffset, end: this.fileSize };
    }

    for (let offset = this.nextUnhintedBlockOffset; offset < this.fileSize; offset += PDF_RANGE_DOWNLOAD_BLOCK_SIZE) {
      const end = Math.min(offset + PDF_RANGE_DOWNLOAD_BLOCK_SIZE, this.fileSize);
      this.nextUnhintedBlockOffset = end;
      if (!this.isDataAvailable(offset, end - offset)) {
        return { offset, end };
      }
    }

    return null;
  }

  /**
   * @param {number} offset
   * @param {Uint8Array} data
   */
  addData(offset, data) {
    if (data.length === 0) return;
    const missing = this.missingRanges(offset, data.length);
    if (missing.length === 0) return;
    for (const range of missing) {
      const start = range.offset - offset;
      const end = range.end - offset;
      // Retain a whole new payload without copying. A trimmed view would keep
      // the overlapping bytes of its original backing buffer alive, so copy it.
      const payload = start === 0 && end === data.length && data.byteLength === data.buffer.byteLength
        ? data
        : data.slice(start, end);
      const chunk = { offset: range.offset, data: payload };
      if (this.chunks.length === 0 || this.chunks[this.chunks.length - 1].offset < chunk.offset) {
        this.chunks.push(chunk);
      } else {
        this.chunks.splice(this._findRangeIndex(this.chunks, chunk.offset) + 1, 0, chunk);
      }
      if (!this.payloadBuffers.has(payload.buffer)) {
        this.payloadBuffers.add(payload.buffer);
        this.payloadBytes += payload.buffer.byteLength;
      }
      this.bytesCached += payload.length;
    }
    this._addRange(offset, offset + data.length);
    invokeCallback(this.progressCallbackId, this.bytesCached, this.fileSize || undefined);
  }

  /**
   * Transfer a complete HTTP 200 body to the normal document loader.
   * @returns {ArrayBuffer|null}
   */
  takeFullData() {
    const data = this.fullData;
    this.fullData = null;
    this.chunks = [];
    this.ranges = new PdfSparseRangeIndex();
    this.bytesCached = 0;
    this.payloadBytes = 0;
    this.payloadBuffers.clear();
    return data;
  }

  /**
   * @param {number} offset
   * @param {number} end
   */
  _addRange(offset, end) {
    this.ranges.add(offset, end);
  }

  /**
   * @param {number} offset
   * @param {number} pBuf
   * @param {number} size
   * @returns {number}
   */
  read(offset, pBuf, size) {
    if (!this.isDataAvailable(offset, size)) return 0;

    const dst = new Uint8Array(Pdfium.memory.buffer, pBuf, size);
    let copied = 0;
    let position = offset;
    let chunkIndex = this._findRangeIndex(this.chunks, offset);
    while (copied < size) {
      const chunk = this.chunks[chunkIndex++];
      if (!chunk) return 0;

      const chunkOffset = position - chunk.offset;
      const bytesToCopy = Math.min(size - copied, chunk.data.length - chunkOffset);
      dst.set(chunk.data.subarray(chunkOffset, chunkOffset + bytesToCopy), copied);
      copied += bytesToCopy;
      position += bytesToCopy;
    }
    return 1;
  }

  /**
   * @param {number} offset
   * @param {number} size
   * @returns {Promise<boolean>} true if range access is usable; false if a complete HTTP 200 body is cached.
   */
  async download(offset, size) {
    this.throwIfCancelled();
    while (!this.hasCompleteResponse) {
      this.throwIfCancelled();
      const range = this.blockAlignedRange(offset, size);
      if (!range) return true;
      const missing = this.missingRanges(range.offset, range.end - range.offset);
      if (missing.length === 0) return true;

      const overlapping = [...this.pendingDownloads].filter((pending) =>
        missing.some((part) => pending.offset < part.end && part.offset < pending.end));
      if (overlapping.length !== 0) {
        // Recheck coverage after the shared work finishes: another caller may
        // have filled the rest, or a server may have returned the whole PDF.
        await Promise.all(overlapping.map((pending) => pending.promise));
        this.throwIfCancelled();
        continue;
      }

      // Reserve before starting fetch, including for reentrant custom fetches.
      // Download holes sequentially so splitting around cached blocks does not
      // turn one request into an unbounded batch of simultaneous transfers.
      const pending = { ...missing[0], promise: null };
      pending.promise = Promise.resolve()
        .then(() => this._downloadRange(pending))
        .finally(() => this.pendingDownloads.delete(pending));
      this.pendingDownloads.add(pending);
      await pending.promise;
    }
    this.throwIfCancelled();
    return false;
  }

  /**
   * @param {ByteRange} range
   * @returns {Promise<boolean>}
   */
  async _downloadRange(range) {
    this.throwIfCancelled();
    if (this.hasCompleteResponse) return false;

    const response = await this._wait(fetch(this.url, {
      signal: this.abortController.signal,
      headers: {
        ...this.headers,
        Range: `bytes=${range.offset}-${range.end - 1}`,
      },
      mode: 'cors',
      credentials: this.fetchCredentials,
      redirect: 'follow',
    }));
    this.throwIfCancelled();
    if (this.hasCompleteResponse) return false;
    if (response.status === 200) {
      const data = new Uint8Array(await this._wait(response.arrayBuffer()));
      this.throwIfCancelled();
      if (this.hasCompleteResponse) return false;
      this.fileSize = data.length;
      // The complete response replaces any earlier partial payloads.
      this.chunks = [];
      this.ranges = new PdfSparseRangeIndex();
      this.bytesCached = 0;
      this.payloadBytes = 0;
      this.payloadBuffers.clear();
      this.hasCompleteResponse = true;
      this.fullData = data.buffer;
      this.addData(0, data);
      return false;
    }

    if (response.status !== 206) {
      throw new Error(`Failed to download PDF range: ${response.status} ${response.statusText}`);
    }

    const contentRange = response.headers.get('content-range');
    let start = range.offset;
    let end = range.end;
    let total = this.fileSize;
    const match = /^bytes\s+(\d+)-(\d+)\/(\d+|\*)$/i.exec(contentRange);
    try {
      if (match) {
        start = parseInt(match[1], 10);
        end = parseInt(match[2], 10) + 1;
        total = match[3] === '*' ? await this.ensureFileSize() : parseInt(match[3], 10);
      } else {
        if (contentRange) throw new Error('Invalid PDF Content-Range response');
        // Some CORS servers do not expose Content-Range. Preserve the existing
        // HEAD fallback, but still require the expected number of body bytes.
        total = await this.ensureFileSize();
        end = Math.min(end, total);
      }
    } catch (error) {
      response.body?.cancel?.()?.catch?.(() => {});
      throw error;
    }
    this.throwIfCancelled();
    if (this.hasCompleteResponse) return false;
    if (!Number.isSafeInteger(total) || total <= 0 ||
        start !== range.offset || end <= start || end > range.end || end > total ||
        (this.fileSize > 0 && this.fileSize !== total)) {
      throw new Error('PDF range response does not match the requested bytes');
    }

    const data = new Uint8Array(await this._wait(response.arrayBuffer()));
    this.throwIfCancelled();
    // A concurrently completed full response already owns all of these bytes.
    if (this.hasCompleteResponse) return false;
    // Disjoint responses can both pass header validation before either body
    // arrives. Check again before accepting bytes from a different revision.
    if (this.fileSize > 0 && this.fileSize !== total) {
      throw new Error('PDF range response file size changed during download');
    }
    if (data.length !== end - start) {
      throw new Error(`Incomplete PDF range response: expected ${end - start} bytes, received ${data.length}`);
    }
    this.fileSize = total;
    this.addData(start, data);
    return true;
  }
}

const PDF_DATA_ERROR = -1;
const PDF_DATA_NOTAVAIL = 0;
const PDF_DATA_AVAIL = 1;
const PDF_FORM_ERROR = -1;
const PDF_FORM_NOTAVAIL = 0;
const PDF_FORM_AVAIL = 1;
const PDF_FORM_NOTEXIST = 2;

/** @type {Object<number, {avail: number, cache: PdfRangeCache, downloadHintsPtr: number, takeSegments: function():ByteRange[]}>} */
const rangeDocumentAvailabilities = {};

/**
 * @param {{url: string, password: string, useProgressiveLoading: boolean, headers: Object.<string, string>, withCredentials: boolean, progressCallbackId: number|undefined}} params
 * @returns {Promise<PdfDocument|PdfError|null>} null means range access was not usable and the caller should fall back.
 */
async function loadDocumentFromUrlWithRangeAccess(params) {
  const requiredExports = [
    'FPDFAvail_Create',
    'FPDFAvail_Destroy',
    'FPDFAvail_IsDocAvail',
    'FPDFAvail_GetDocument',
    'FPDFAvail_IsPageAvail',
    'FPDFAvail_IsFormAvail',
  ];
  if (!requiredExports.every((name) => typeof Pdfium.wasmExports[name] === 'function')) {
    return null;
  }

  const cache = new PdfRangeCache(params.url, params.headers, params.withCredentials, params.progressCallbackId);
  const initialRangeSize = 64 * 1024;
  let rangeUsable;
  try {
    rangeUsable = await cache.download(0, initialRangeSize);
  } catch (error) {
    if (error instanceof PdfRangeFileSizeError) {
      cache.dispose();
      return null;
    }
    throw error;
  }
  if (!rangeUsable) {
    const data = cache.takeFullData();
    if (data !== null) {
      return loadDocumentFromData({
        data,
        password: params.password,
        useProgressiveLoading: params.useProgressiveLoading,
      });
    }
    return null;
  }
  if (cache.fileSize <= 0) return null;

  const fileAvailSize = 8; // FX_FILEAVAIL: int version + function pointer
  const downloadHintsSize = 8; // FX_DOWNLOADHINTS: int version + function pointer
  const fileAccessSize = 12; // FPDF_FILEACCESS: length + getBlock + param
  let fileAvailPtr = 0;
  let downloadHintsPtr = 0;
  let fileAccessPtr = 0;
  let isDataAvailCallback = 0;
  let addSegmentCallback = 0;
  let getBlockCallback = 0;
  let avail = 0;
  let docHandle = 0;
  let disposed = false;
  /** @type {ByteRange[]} */
  let pendingSegments = [];

  const dispose = () => {
    if (disposed) return;
    disposed = true;
    if (docHandle) delete rangeDocumentAvailabilities[docHandle];
    if (avail) Pdfium.wasmExports.FPDFAvail_Destroy(avail);
    if (isDataAvailCallback) Pdfium.removeFunction(isDataAvailCallback);
    if (addSegmentCallback) Pdfium.removeFunction(addSegmentCallback);
    if (getBlockCallback) Pdfium.removeFunction(getBlockCallback);
    if (fileAvailPtr) Pdfium.wasmExports.free(fileAvailPtr);
    if (downloadHintsPtr) Pdfium.wasmExports.free(downloadHintsPtr);
    if (fileAccessPtr) Pdfium.wasmExports.free(fileAccessPtr);
    cache.dispose();
  };

  try {
    fileAvailPtr = Pdfium.wasmExports.malloc(fileAvailSize);
    downloadHintsPtr = Pdfium.wasmExports.malloc(downloadHintsSize);
    fileAccessPtr = Pdfium.wasmExports.malloc(fileAccessSize);
    if (!fileAvailPtr || !downloadHintsPtr || !fileAccessPtr) {
      throw new Error('Failed to allocate PDF range access structures');
    }

    isDataAvailCallback = Pdfium.addFunction((_pThis, offset, size) => {
      return cache.isDataAvailable(offset, size) ? 1 : 0;
    }, 'iiii');
    addSegmentCallback = Pdfium.addFunction((_pThis, offset, size) => {
      pendingSegments.push({ offset, end: offset + size });
    }, 'viii');
    getBlockCallback = Pdfium.addFunction((_param, position, pBuf, size) => {
      return cache.read(position, pBuf, size);
    }, 'iiiii');

    const fileAvail = new Uint32Array(Pdfium.memory.buffer, fileAvailPtr, fileAvailSize >> 2);
    fileAvail[0] = 1;
    fileAvail[1] = isDataAvailCallback;

    const downloadHints = new Uint32Array(Pdfium.memory.buffer, downloadHintsPtr, downloadHintsSize >> 2);
    downloadHints[0] = 1;
    downloadHints[1] = addSegmentCallback;

    const fileAccess = new Uint32Array(Pdfium.memory.buffer, fileAccessPtr, fileAccessSize >> 2);
    fileAccess[0] = cache.fileSize;
    fileAccess[1] = getBlockCallback;
    fileAccess[2] = 0;

    avail = Pdfium.wasmExports.FPDFAvail_Create(fileAvailPtr, fileAccessPtr);
    if (!avail) {
      dispose();
      return null;
    }

    const docResult = await _waitForPdfAvailability(cache, () => Pdfium.wasmExports.FPDFAvail_IsDocAvail(avail, downloadHintsPtr), () => {
      const segments = pendingSegments;
      pendingSegments = [];
      return segments;
    });
    if (docResult === PDF_DATA_ERROR) {
      throw new Error('Failed to make PDF document data available');
    }

    const passwordPtr = StringUtils.allocateUTF8(params.password);
    try {
      docHandle = Pdfium.wasmExports.FPDFAvail_GetDocument(avail, passwordPtr);
    } finally {
      StringUtils.freeUTF8(passwordPtr);
    }
    if (!docHandle) {
      dispose();
      return _loadDocument(docHandle, params.useProgressiveLoading, () => {});
    }

    const formResult = await _waitForPdfAvailability(
      cache,
      () => Pdfium.wasmExports.FPDFAvail_IsFormAvail(avail, downloadHintsPtr),
      () => {
        const segments = pendingSegments;
        pendingSegments = [];
        return segments;
      },
      [PDF_FORM_AVAIL, PDF_FORM_NOTEXIST],
      PDF_FORM_ERROR
    );
    if (formResult === PDF_FORM_ERROR) {
      throw new Error('Failed to make PDF form data available');
    }

    rangeDocumentAvailabilities[docHandle] = {
      avail,
      cache,
      downloadHintsPtr,
      takeSegments: () => {
        const segments = pendingSegments;
        pendingSegments = [];
        return segments;
      },
    };

    const pageCount = Pdfium.wasmExports.FPDF_GetPageCount(docHandle);
    if (params.useProgressiveLoading) {
      await _ensurePageAvailable(docHandle, 0);
    } else {
      for (let i = 0; i < pageCount; i++) {
        await _ensurePageAvailable(docHandle, i);
      }
    }

    return _loadDocument(docHandle, params.useProgressiveLoading, dispose);
  } catch (e) {
    if (docHandle) {
      try {
        Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
      } catch (_) {}
    }
    dispose();
    throw e;
  }
}

/**
 * @param {number} docHandle
 * @param {number} pageIndex
 * @param {PdfDocumentLifetime|(function():void)|undefined} assertActiveOrLifetime
 */
async function _ensurePageAvailable(docHandle, pageIndex, assertActiveOrLifetime) {
  const assertActive = typeof assertActiveOrLifetime === 'function'
    ? assertActiveOrLifetime
    : () => assertActiveOrLifetime?.assertOpen();
  assertActive();
  const availability = rangeDocumentAvailabilities[docHandle];
  if (!availability) return;

  const result = await _waitForPdfAvailability(
    availability.cache,
    () => Pdfium.wasmExports.FPDFAvail_IsPageAvail(availability.avail, pageIndex, availability.downloadHintsPtr),
    availability.takeSegments,
    [PDF_DATA_AVAIL],
    PDF_DATA_ERROR,
    assertActive,
  );
  assertActive();
  if (result === PDF_DATA_ERROR) {
    throw new Error(`Failed to make PDF page ${pageIndex} data available`);
  }
}

/**
 * @param {PdfRangeCache} cache
 * @param {function():number} check
 * @param {function():ByteRange[]} takeSegments
 * @param {number[]} availableResults
 * @param {number} errorResult
 * @param {function():void} assertActive
 * @returns {Promise<number>}
 */
async function _waitForPdfAvailability(
  cache,
  check,
  takeSegments,
  availableResults = [PDF_DATA_AVAIL],
  errorResult = PDF_DATA_ERROR,
  assertActive = () => {},
) {
  for (let i = 0; i < 1000; i++) {
    assertActive();
    cache.throwIfCancelled?.();
    const result = check();
    const segments = takeSegments();
    if (availableResults.includes(result)) return result;
    if (result === errorResult) return result;
    if (result !== PDF_DATA_NOTAVAIL && result !== PDF_FORM_NOTAVAIL) return result;
    if (segments.length === 0) {
      const segment = await cache.nextUnhintedBlock();
      assertActive();
      cache.throwIfCancelled?.();
      if (!segment) {
        return availableResults[0];
      }
      const size = segment.end - segment.offset;
      const rangeUsable = await cache.download(segment.offset, size);
      assertActive();
      cache.throwIfCancelled?.();
      if (!rangeUsable && !cache.isDataAvailable(0, cache.fileSize)) {
        throw new Error('PDF range response did not expose usable Content-Range metadata');
      }
      continue;
    }
    for (const segment of _mergeDownloadSegments(segments)) {
      for (const missing of cache.missingRanges(segment.offset, segment.end - segment.offset)) {
        const size = missing.end - missing.offset;
        const rangeUsable = await cache.download(missing.offset, size);
        assertActive();
        cache.throwIfCancelled?.();
        // PDFium's hints can extend past EOF; a complete response is sufficient.
        if (!rangeUsable && !cache.isDataAvailable(0, cache.fileSize)) {
          throw new Error('PDF range response did not expose usable Content-Range metadata');
        }
      }
    }
  }
  throw new Error('Timed out while waiting for PDF range data availability');
}

/**
 * @param {ByteRange[]} segments
 * @returns {ByteRange[]}
 */
function _mergeDownloadSegments(segments) {
  const sorted = segments
    .filter((segment) => segment.end > segment.offset)
    .map((segment) => ({
      offset: Math.floor(segment.offset / PDF_RANGE_DOWNLOAD_BLOCK_SIZE) * PDF_RANGE_DOWNLOAD_BLOCK_SIZE,
      end: Math.ceil(segment.end / PDF_RANGE_DOWNLOAD_BLOCK_SIZE) * PDF_RANGE_DOWNLOAD_BLOCK_SIZE,
    }))
    .sort((a, b) => a.offset - b.offset);
  /** @type {ByteRange[]} */
  const merged = [];
  for (const segment of sorted) {
    const last = merged[merged.length - 1];
    if (!last || segment.offset > last.end) {
      merged.push({ offset: segment.offset, end: segment.end });
    } else {
      last.end = Math.max(last.end, segment.end);
    }
  }
  return merged;
}

/** @type {Map<number, {buffer: number, size: number, fileName: string|null, dispose: function():void}>} */
const documentDataSources = new Map();
let nextDocumentDataSourceId = 0;

/**
 * Register one backing source for all password attempts of a pending open.
 * The successful document takes ownership; a failed or abandoned open releases the source explicitly.
 * @param {{data: ArrayBuffer}} params
 */
function registerDocumentData({ data }) {
  const sourceId = ++nextDocumentDataSourceId;
  const size = data.byteLength;
  let buffer = 0;
  let fileName = null;
  let disposed = false;
  const dispose = () => {
    if (disposed) return;
    disposed = true;
    documentDataSources.delete(sourceId);
    if (buffer) Pdfium.wasmExports.free(buffer);
    if (fileName) fileSystem.unregisterFile(fileName);
  };
  try {
    if (size < 1024 * 1024) {
      buffer = Pdfium.wasmExports.malloc(Math.max(size, 1));
      if (!buffer) throw new Error(`Failed to allocate memory for PDF data (${size} bytes)`);
      new Uint8Array(Pdfium.memory.buffer, buffer, size).set(new Uint8Array(data));
    } else {
      // Distinct opens must not overwrite or unregister another document's lazy reads.
      fileName = `/tmp/pdfrx-data-${sourceId}.pdf`;
      fileSystem.registerFileWithData(fileName, data);
    }
    documentDataSources.set(sourceId, { buffer, size, fileName, dispose });
    return { sourceId };
  } catch (error) {
    dispose();
    throw error;
  }
}

/** @param {{sourceId: number}} params */
function releaseDocumentData({ sourceId }) {
  documentDataSources.get(sourceId)?.dispose();
  return {};
}

/**
 * Password failures leave the pending source registered, without allocating or copying it again.
 * @param {{sourceId: number, password?: string, useProgressiveLoading?: boolean}} params
 */
function loadDocumentFromRegisteredData({ sourceId, password, useProgressiveLoading }) {
  const source = documentDataSources.get(sourceId);
  if (!source) throw new Error('PDF data source has already been released or opened');
  let passwordPtr = 0;
  let fileNamePtr = 0;
  let docHandle = 0;
  try {
    passwordPtr = StringUtils.allocateUTF8(password || '');
    if (source.fileName) {
      fileNamePtr = StringUtils.allocateUTF8(source.fileName);
      docHandle = Pdfium.wasmExports.FPDF_LoadDocument(fileNamePtr, passwordPtr);
    } else {
      docHandle = Pdfium.wasmExports.FPDF_LoadMemDocument(source.buffer, source.size, passwordPtr);
    }
  } finally {
    StringUtils.freeUTF8(passwordPtr);
    StringUtils.freeUTF8(fileNamePtr);
  }

  try {
    // On initialization failure _loadDocument releases its own form resources.
    // Keep the source alive until the native document has been closed below.
    const result = _loadDocument(docHandle, useProgressiveLoading, () => {});
    if (docHandle) {
      disposers[docHandle] = source.dispose;
      documentDataSources.delete(sourceId);
    }
    return result;
  } catch (error) {
    try {
      if (docHandle) Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
    } finally {
      delete missingFonts[docHandle];
      source.dispose();
    }
    throw error;
  }
}

/**
 * @param {{data: ArrayBuffer, password: string|undefined, useProgressiveLoading: boolean|undefined}} params
 */
function loadDocumentFromData(params) {
  const { sourceId } = registerDocumentData(params);
  try {
    return loadDocumentFromRegisteredData({
      sourceId,
      password: params.password,
      useProgressiveLoading: params.useProgressiveLoading,
    });
  } finally {
    // Success transfers the source to the document; failure still owns it here.
    releaseDocumentData({ sourceId });
  }
}

/** @type {Object<number, function():void>} */
const disposers = {};

/** @type {Map<number, PdfDocumentLifetime>} */
const documentLifetimes = new Map();
/** @type {Map<number, PdfDocumentLifetime>} */
const pageLifetimes = new Map();
let nextDocumentId = 0;

/** Owns a native document until every operation that borrowed it has unwound. */
class PdfDocumentLifetime {
  constructor(docHandle, formHandle, formInfo) {
    this.docHandle = docHandle;
    this.formHandle = formHandle;
    this.formInfo = formInfo;
    this.documentId = ++nextDocumentId;
    this.activeOperations = 0;
    this.closing = false;
    this.pages = new Set();
    this.closePromise = null;
    documentLifetimes.set(docHandle, this);
  }

  assertOpen() {
    if (this.closing || documentLifetimes.get(this.docHandle) !== this) {
      throw new Error('PDF document is closed');
    }
  }

  close() {
    if (this.closePromise) return this.closePromise;
    this.closing = true;
    this.closePromise = new Promise((resolve, reject) => {
      this.resolveClose = resolve;
      this.rejectClose = reject;
    });
    renderQueue.cancelDocument(this.docHandle, {
      documentId: this.documentId,
      error: new Error('PDF document is closed'),
    });
    rangeDocumentAvailabilities[this.docHandle]?.cache.cancel();
    if (this.activeOperations === 0) this._finishClose();
    return this.closePromise;
  }

  _finishClose() {
    const { docHandle } = this;
    try {
      for (const pageHandle of this.pages) {
        pageLifetimes.delete(pageHandle);
        Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
      }
      this.pages.clear();
      if (this.formHandle) {
        try { Pdfium.wasmExports.FPDFDOC_ExitFormFillEnvironment(this.formHandle); } catch (_) {}
      }
      Pdfium.wasmExports.free(this.formInfo);
      try {
        _closeFreeTextFonts(docHandle);
        Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
      } finally {
        disposers[docHandle]?.();
      }
      this.resolveClose({ message: 'Document closed' });
    } catch (error) {
      this.rejectClose(error);
    } finally {
      documentLifetimes.delete(docHandle);
      delete disposers[docHandle];
      delete missingFonts[docHandle];
    }
  }
}

function _getDocumentLifetime(params) {
  const lifetime = documentLifetimes.get(params.docHandle);
  if (!lifetime || (params.documentId != null && params.documentId !== lifetime.documentId)) {
    throw new Error('PDF document is closed');
  }
  lifetime.assertOpen();
  return lifetime;
}

async function _withDocumentOperation(params, operation) {
  const lifetime = _getDocumentLifetime(params);
  lifetime.activeOperations++;
  try {
    const result = await operation(lifetime);
    if (lifetime.closing) {
      result?.result?.imageBitmap?.close();
    }
    lifetime.assertOpen();
    return result;
  } finally {
    lifetime.activeOperations--;
    if (lifetime.closing && lifetime.activeOperations === 0) lifetime._finishClose();
  }
}

/** @typedef {{face: string, weight: number, italic: boolean, charset: number, pitch_family: number}} FontQuery
 * @typedef {Object<string, FontQuery>} FontQueries
 */
/** @type {FontQueries} */
let lastMissingFonts = {};

/** @type {Object<number, FontQueries>} */
let missingFonts = {};

/**
 *
 * @param {number} docHandle
 * @returns {FontQueries} Missing fonts new found.
 */
function _updateMissingFonts(docHandle) {
  if (Object.keys(lastMissingFonts).length === 0) return;

  const existing = missingFonts[docHandle] ?? {};
  missingFonts[docHandle] = { ...existing, ...lastMissingFonts };
  const result = lastMissingFonts;
  lastMissingFonts = {};
  return result;
}

function _captureMissingFonts(fonts, operation) {
  const previous = lastMissingFonts;
  lastMissingFonts = fonts;
  try {
    return operation();
  } finally {
    lastMissingFonts = previous;
  }
}

function _resetMissingFonts() {
  missingFonts = {};
}

/**
 * @typedef {{docHandle: number, documentId: number, permissions: number, securityHandlerRevision: number, pages: PdfPage[], formHandle: number, formInfo: number, missingFonts: FontQueries}} PdfDocument
 * @typedef {{pageIndex: number, width: number, height: number, rotation: number, isLoaded: boolean, bbLeft: number, bbBottom: number}} PdfPage
 * @typedef {{errorCode: number, errorCodeStr: string|undefined, message: string}} PdfError
 */

/**
 * @param {number} docHandle
 * @param {boolean} useProgressiveLoading
 * @param {function():void} onDispose
 * @returns {PdfDocument|PdfError}
 */
function _loadDocument(docHandle, useProgressiveLoading, onDispose) {
  let formInfo = 0;
  let formHandle = 0;
  try {
    if (!docHandle) {
      const error = Pdfium.wasmExports.FPDF_GetLastError();
      const errorStr = _errorMappings[error];
      return {
        errorCode: error,
        errorCodeStr: _errorMappings[error],
        message: `Failed to load document`,
      };
    }

    Pdfium.restoreOptRodataGuard();

    missingFonts[docHandle] = {};
    lastMissingFonts = {};

    const pageCount = Pdfium.wasmExports.FPDF_GetPageCount(docHandle);
    const permissions = Pdfium.wasmExports.FPDF_GetDocPermissions(docHandle);
    const securityHandlerRevision = Pdfium.wasmExports.FPDF_GetSecurityHandlerRevision(docHandle);

    const formInfoSize = 35 * 4;
    formInfo = Pdfium.wasmExports.malloc(formInfoSize);
    const uint32 = new Uint32Array(Pdfium.memory.buffer, formInfo, formInfoSize >> 2);
    uint32.fill(0); // PDFium calls any non-null callback, and malloc does not clear memory
    uint32[0] = 1; // version
    formHandle = Pdfium.wasmExports.FPDFDOC_InitFormFillEnvironment(docHandle, formInfo);
    const formType =
      typeof Pdfium.wasmExports.FPDF_GetFormType === 'function'
        ? Pdfium.wasmExports.FPDF_GetFormType(docHandle)
        : 0;

    const pages = _loadPagesInLimitedTime(docHandle, 0, useProgressiveLoading ? 1 : null);
    if (useProgressiveLoading) {
      const firstPage = pages[0];
      for (let i = 1; i < pageCount; i++) {
        pages.push({
          pageIndex: i,
          width: firstPage.width,
          height: firstPage.height,
          rotation: firstPage.rotation,
          isLoaded: false,
          bbLeft: 0,
          bbBottom: 0,
        });
      }
    }
    disposers[docHandle] = onDispose;
    const lifetime = new PdfDocumentLifetime(docHandle, formHandle, formInfo);
    _updateMissingFonts(docHandle);

    return {
      docHandle: docHandle,
      documentId: lifetime.documentId,
      permissions: permissions,
      securityHandlerRevision: securityHandlerRevision,
      pages: pages,
      formHandle: formHandle,
      formInfo: formInfo,
      formType: formType,
      missingFonts: missingFonts[docHandle],
    };
  } catch (e) {
    try {
      if (formHandle !== 0) Pdfium.wasmExports.FPDFDOC_ExitFormFillEnvironment(formHandle);
    } catch (e) {}
    Pdfium.wasmExports.free(formInfo);
    delete disposers[docHandle];
    documentLifetimes.delete(docHandle);
    onDispose();
    throw e;
  }
}

/**
 * @param {number} docHandle
 * @param {number} pagesLoadedCountSoFar
 * @param {number|null} maxPageCountToLoadAdditionally
 * @param {number} timeoutMs
 * @returns {PdfPage[]}
 */
function _loadPagesInLimitedTime(docHandle, pagesLoadedCountSoFar, maxPageCountToLoadAdditionally, timeoutMs) {
  const pageCount = Pdfium.wasmExports.FPDF_GetPageCount(docHandle);
  const t = timeoutMs != null ? Date.now() + timeoutMs : null;
  /** @type {PdfPage[]} */
  const pages = [];
  _resetMissingFonts();
  for (let i = pagesLoadedCountSoFar; i < pageCount; i++) {
    pages.push(_loadPageMetadata(docHandle, i));
    if (maxPageCountToLoadAdditionally != null && pages.length >= maxPageCountToLoadAdditionally) {
      break;
    }
    if (t != null && Date.now() > t) {
      break;
    }
  }
  _updateMissingFonts(docHandle);
  return pages;
}

/**
 * @param {number} docHandle
 * @param {number} pagesLoadedCountSoFar
 * @param {number[]} loadedPageIndices
 * @param {number|null} maxPageCountToLoadAdditionally
 * @param {number} timeoutMs
 * @returns {Promise<{pages: PdfPage[], missingFonts: Object}>}
 */
async function _loadPagesInLimitedTimeAsync(
  docHandle,
  pagesLoadedCountSoFar,
  loadedPageIndices,
  maxPageCountToLoadAdditionally,
  timeoutMs,
  lifetime,
) {
  const pageCount = Pdfium.wasmExports.FPDF_GetPageCount(docHandle);
  const loadedPages = new Set(loadedPageIndices);
  const t = timeoutMs != null ? Date.now() + timeoutMs : null;
  /** @type {PdfPage[]} */
  const pages = [];
  const fonts = {};
  for (let i = pagesLoadedCountSoFar; i < pageCount; i++) {
    if (loadedPages.has(i)) {
      continue;
    }
    await _ensurePageAvailable(docHandle, i, lifetime);
    lifetime.assertOpen();
    pages.push(_captureMissingFonts(fonts, () => _loadPageMetadata(docHandle, i)));
    if (pages.length % 8 === 0) {
      await new Promise(resolve => setTimeout(resolve, 0));
      lifetime.assertOpen();
    }
    if (maxPageCountToLoadAdditionally != null && pages.length >= maxPageCountToLoadAdditionally) {
      break;
    }
    if (t != null && Date.now() > t) {
      break;
    }
  }
  return { pages, missingFonts: fonts };
}

/**
 * Loads the pages listed in `pageIndices`, in that order, until `timeoutMs` elapses.
 * At least one page is loaded per call. Indices outside the document are ignored.
 * @param {number} docHandle
 * @param {number[]} pageIndices
 * @param {number} timeoutMs
 * @returns {Promise<{pages: PdfPage[], missingFonts: Object}>}
 */
async function _loadPageIndicesInLimitedTimeAsync(docHandle, pageIndices, timeoutMs, lifetime) {
  const pageCount = Pdfium.wasmExports.FPDF_GetPageCount(docHandle);
  const t = Date.now() + timeoutMs;
  /** @type {PdfPage[]} */
  const pages = [];
  const fonts = {};
  for (const i of pageIndices) {
    if (i < 0 || i >= pageCount) {
      continue;
    }
    await _ensurePageAvailable(docHandle, i, lifetime);
    lifetime.assertOpen();
    pages.push(_captureMissingFonts(fonts, () => _loadPageMetadata(docHandle, i)));
    if (pages.length % 8 === 0) {
      await new Promise(resolve => setTimeout(resolve, 0));
      lifetime.assertOpen();
    }
    if (Date.now() > t) {
      break;
    }
  }
  return { pages, missingFonts: fonts };
}

/**
 * `pageIndices`, when present, lists the unloaded pages in the order they should be measured
 * (e.g. spreading outward from the page being displayed); otherwise pages are measured from
 * `firstPageIndex` onward, skipping `loadedPageIndices`.
 * @param {{docHandle: number, firstPageIndex: number, loadedPageIndices: number[], pageIndices?: number[], loadUnitDuration: number}} params
 * @returns {{pages: PdfPage[], missingFonts: FontQueries}}
 */
function loadPagesProgressively(params) {
  return _withDocumentOperation(params, (lifetime) => _loadPagesProgressively(params, lifetime));
}

async function _loadPagesProgressively(params, lifetime) {
  const { docHandle, firstPageIndex, loadedPageIndices, pageIndices, loadUnitDuration } = params;
  return pageIndices
    ? await _loadPageIndicesInLimitedTimeAsync(docHandle, pageIndices, loadUnitDuration, lifetime)
    : await _loadPagesInLimitedTimeAsync(docHandle, firstPageIndex, loadedPageIndices, null, loadUnitDuration, lifetime);
}

/**
 * 
 * @param {{docHandle: number, pageIndices: number[]|undefined, currentPagesCount: number}} params
 * @returns {{pages: PdfPage[], missingFonts: FontQueries}}
 */
function reloadPages(params) {
  return _withDocumentOperation(params, (lifetime) => _reloadPages(params, lifetime));
}

async function _reloadPages(params, lifetime) {
  const { docHandle, pageIndices, currentPagesCount } = params;
  /** @type {PdfPage[]} */
  const pages = [];
  const pageCount = Pdfium.wasmExports.FPDF_GetPageCount(docHandle);
  /** @type {number[]} */
  const indicesToLoad = [];
  if (pageIndices) {
    const requestedPageIndices = [...new Set(pageIndices)].sort((a, b) => a - b);
    for (const pageIndex of requestedPageIndices) {
      if (pageIndex < 0 || pageIndex >= pageCount) {
        throw new Error(`Invalid page index ${pageIndex} (page count: ${pageCount})`);
      }
      if (pageIndex < currentPagesCount) {
        indicesToLoad.push(pageIndex);
      }
    }
    for (let i = currentPagesCount; i < pageCount; i++) {
      indicesToLoad.push(i);
    }
  } else {
    for (let i = 0; i < pageCount; i++) {
      indicesToLoad.push(i);
    }
  }

  const fonts = {};
  for (const pageIndex of indicesToLoad) {
    await _ensurePageAvailable(docHandle, pageIndex, lifetime);
    lifetime.assertOpen();
    pages.push(_captureMissingFonts(fonts, () => _loadPageMetadata(docHandle, pageIndex)));
    if (pages.length % 8 === 0) {
      await new Promise(resolve => setTimeout(resolve, 0));
      lifetime.assertOpen();
    }
  }
  return { pages, missingFonts: fonts };
}

/**
 * @param {number} docHandle
 * @param {number} pageIndex
 * @returns {PdfPage}
 */
function _loadPageMetadata(docHandle, pageIndex) {
  const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(docHandle, pageIndex);
  if (!pageHandle) {
    const error = Pdfium.wasmExports.FPDF_GetLastError();
    throw new Error(`FPDF_LoadPage failed (${_getErrorMessage(error)})`);
  }
  const rectBuffer = Pdfium.wasmExports.malloc(4 * 4);
  try {
    Pdfium.wasmExports.FPDF_GetPageBoundingBox(pageHandle, rectBuffer);
    const rect = new Float32Array(Pdfium.memory.buffer, rectBuffer, 4);
    const bbLeft = rect[0];
    const bbBottom = rect[3];
    return {
      pageIndex: pageIndex,
      width: Pdfium.wasmExports.FPDF_GetPageWidthF(pageHandle),
      height: Pdfium.wasmExports.FPDF_GetPageHeightF(pageHandle),
      rotation: Pdfium.wasmExports.FPDFPage_GetRotation(pageHandle),
      isLoaded: true,
      bbLeft,
      bbBottom,
    };
  } finally {
    Pdfium.wasmExports.free(rectBuffer);
    Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
  }
}

/**
 * @param {{docHandle: number, documentId?: number}} params
 */
function closeDocument(params) {
  const lifetime = documentLifetimes.get(params.docHandle);
  if (!lifetime || (params.documentId != null && params.documentId !== lifetime.documentId)) {
    return { message: 'Document closed' };
  }
  return lifetime.close();
}

/**
 * @typedef {{pageIndex: number, command: string, params: number[]}} PdfDest
 * @typedef {{title: string, dest: PdfDest, children: OutlineNode[]}} OutlineNode
 */

/**
 * @param {{docHandle: number}} params
 * @return {OutlineNode[]}
 */
function loadOutline(params) {
  _getDocumentLifetime(params);
  return {
    outline: _getOutlineNodeSiblings(
      Pdfium.wasmExports.FPDFBookmark_GetFirstChild(params.docHandle, null),
      params.docHandle
    ),
  };
}

/**
 * @param {number} bookmark
 * @param {number} docHandle
 * @param {Set<number>} [visited]
 * @return {OutlineNode[]}
 */
function _getOutlineNodeSiblings(bookmark, docHandle, visited = new Set()) {
  /** @type {OutlineNode[]} */
  const siblings = [];
  // PDFium leaves circular bookmark references to the caller, so stop at an entry that was already visited;
  // otherwise a damaged or malicious outline would loop forever in the worker.
  while (bookmark && !visited.has(bookmark)) {
    visited.add(bookmark);
    const titleBufSize = Pdfium.wasmExports.FPDFBookmark_GetTitle(bookmark, null, 0);
    const titleBuf = Pdfium.wasmExports.malloc(titleBufSize);
    Pdfium.wasmExports.FPDFBookmark_GetTitle(bookmark, titleBuf, titleBufSize);
    const title = StringUtils.utf16BytesToString(new Uint8Array(Pdfium.memory.buffer, titleBuf, titleBufSize));
    Pdfium.wasmExports.free(titleBuf);
    siblings.push({
      title: title,
      dest: _pdfDestFromDest(Pdfium.wasmExports.FPDFBookmark_GetDest(docHandle, bookmark), docHandle),
      children: _getOutlineNodeSiblings(Pdfium.wasmExports.FPDFBookmark_GetFirstChild(docHandle, bookmark), docHandle, visited),
    });
    bookmark = Pdfium.wasmExports.FPDFBookmark_GetNextSibling(docHandle, bookmark);
  }
  return siblings;
}

/**
 * @param {{docHandle: number, pageIndex: number}} params
 * @return {number} Page handle
 */
function loadPage(params) {
  return _withDocumentOperation(params, (lifetime) => _loadPage(params, lifetime));
}

async function _loadPage(params, lifetime) {
  await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
  lifetime.assertOpen();
  const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(params.docHandle, params.pageIndex);
  if (!pageHandle) {
    throw new Error(`Failed to load page ${params.pageIndex} from document ${params.docHandle}`);
  }
  lifetime.pages.add(pageHandle);
  pageLifetimes.set(pageHandle, lifetime);
  return { pageHandle: pageHandle, documentId: lifetime.documentId };
}

/**
 * @param {{pageHandle: number, documentId?: number}} params
 */
function closePage(params) {
  const lifetime = pageLifetimes.get(params.pageHandle);
  if (lifetime && (params.documentId == null || params.documentId === lifetime.documentId)) {
    lifetime.pages.delete(params.pageHandle);
    pageLifetimes.delete(params.pageHandle);
    Pdfium.wasmExports.FPDF_ClosePage(params.pageHandle);
  }
  return { message: 'Page closed' };
}

/**
 * Serializes ready render work while letting range downloads progress independently.
 * Each dispatch yields to worker messages, including cancellation and visible-page requests.
 * A synchronous PDFium render cannot be interrupted by an incoming worker message.
 */
class PdfRenderQueue {
  constructor(prepare, render, schedule = _scheduleRenderTask) {
    this.prepare = prepare;
    this.render = render;
    this.schedule = schedule;
    this.queues = [new Map(), new Map(), new Map()];
    this.jobs = new Set();
    this.requests = new Map();
    this.scheduled = false;
    this.nextOrder = 0;
    this.priorityOvertakes = 0;
  }

  enqueue(params, lifetime) {
    if (params.renderId != null && this.requests.has(params.renderId)) {
      return Promise.reject(new Error('Duplicate pending render request'));
    }
    return new Promise((resolve, reject) => {
      const priority = params.priority === 0 || params.priority === 2 ? params.priority : 1;
      const documentId = lifetime?.documentId ?? params.documentId;
      const job = {
        params,
        lifetime,
        documentId,
        priority,
        resolve,
        reject,
        ready: false,
        cancelled: false,
        settled: false,
      };
      job.assertActive = () => {
        if (job.cancelled) throw new Error('PDF page rendering was cancelled');
        job.lifetime?.assertOpen();
      };
      this.jobs.add(job);
      if (params.renderId != null) this.requests.set(params.renderId, job);
      this._queue(job);
    });
  }

  cancel(renderIds) {
    for (const id of renderIds) {
      const job = this.requests.get(id);
      if (job) this._cancel(job);
    }
  }

  cancelDocument(docHandle, { documentId, error } = {}) {
    for (const job of [...this.jobs]) {
      if (job.params.docHandle !== docHandle) continue;
      if (documentId != null && job.documentId != null && job.documentId !== documentId) continue;
      if (error !== undefined) {
        job.cancelled = true;
        this._finish(job, null, error);
      } else {
        this._cancel(job);
      }
    }
  }

  _cancel(job) {
    job.cancelled = true;
    this._finish(job, { cancelled: true });
  }

  _finish(job, result, error) {
    if (job.settled) return;
    job.settled = true;
    this.queues[job.priority].delete(job);
    this.jobs.delete(job);
    if (job.params.renderId != null) this.requests.delete(job.params.renderId);
    if (error !== undefined) job.reject(error);
    else job.resolve(result);
  }

  _queue(job) {
    if (job.settled) return;
    job.order = this.nextOrder++;
    this.queues[job.priority].set(job, job);
    this._schedule();
  }

  _schedule() {
    if (this.scheduled || !this.queues.some((queue) => queue.size)) return;
    this.scheduled = true;
    this.schedule(() => {
      this.scheduled = false;
      this._dispatch();
    });
  }

  _dispatch() {
    const candidates = this.queues.map((queue) => queue.values().next().value).filter(Boolean);
    if (!candidates.length) return;
    const oldest = candidates.reduce((a, b) => a.order < b.order ? a : b);
    // Allow at most eight priority overtakes before serving the oldest ready work.
    const job = this.priorityOvertakes >= 8 ? oldest : candidates[0];
    this.priorityOvertakes = job === oldest ? 0 : this.priorityOvertakes + 1;
    this.queues[job.priority].delete(job);
    try {
      if (!job.ready) {
        // Preparation can await HTTP. It must not hold up ready work from another page/document.
        Promise.resolve(this.prepare(job)).then(() => {
          job.ready = true;
          this._queue(job);
        }, (error) => this._finish(job, null, error));
      } else {
        const result = this.render(job);
        this._finish(job, result);
      }
    } catch (error) {
      this._finish(job, null, error);
    }
    this._schedule();
  }
}

let renderTaskChannel;
let renderTaskCallback;
function _scheduleRenderTask(callback) {
  // MessageChannel avoids the minimum delay applied to deeply nested setTimeout calls.
  if (typeof MessageChannel === 'undefined') {
    setTimeout(callback, 0);
    return;
  }
  if (!renderTaskChannel) {
    renderTaskChannel = new MessageChannel();
    renderTaskChannel.port1.onmessage = () => {
      const task = renderTaskCallback;
      renderTaskCallback = null;
      task();
    };
  }
  renderTaskCallback = callback;
  renderTaskChannel.port2.postMessage(null);
}

const renderQueue = new PdfRenderQueue(
  (job) => _ensurePageAvailable(job.params.docHandle, job.params.pageIndex, job.assertActive),
  (job) => { job.assertActive(); return _renderPage(job.params); },
);

function renderPage(params) {
  return _withDocumentOperation(params, (lifetime) => renderQueue.enqueue(params, lifetime));
}

function cancelRender(params) {
  renderQueue.cancel(params.renderIds ?? []);
  return { cancelled: true };
}

/**
 *
 * @param {{
 * docHandle: number,
 * pageIndex: number,
 * x: number,
 * y: number,
 * width: number,
 * height: number,
 * fullWidth: number,
 * fullHeight: number,
 * backgroundColor: number,
 * rotation: number,
 * annotationRenderingMode: number,
 * flags: number,
 * formHandle: number
 * }} params
 * @returns {{
 * imageData: ArrayBuffer|null,
 * width: number,
 * height: number,
 * missingFonts: FontQueries
 * }}
 */
function _renderPage(params) {
  const fonts = {};
  return _captureMissingFonts(fonts, () => _renderPageWithFonts(params, fonts));
}

// Match PdfDarkModeToneCurve.transformRgb. The 511 samples come from the Dart caller.
function applyToneCurve(page, samples, preserveVectorArtwork) {
  const api = Pdfium.wasmExports;
  const scratch = api.malloc(16);
  if (!scratch) throw new Error('Failed to allocate color components');
  try {
    const objects = [];
    for (let i = 0, n = api.FPDFPage_CountObjects(page); i < n; i++) objects.push(api.FPDFPage_GetObject(page, i));
    const visited = new Set();
    while (objects.length) {
      const obj = objects.pop();
      if (!obj || visited.has(obj)) continue;
      visited.add(obj);
      const type = api.FPDFPageObj_GetType(obj);
      if (type === 5) { // FPDF_PAGEOBJ_FORM
        // Keep grouped vector drawings, including labels, intact.
        if (preserveVectorArtwork) continue;
        for (let i = 0, n = api.FPDFFormObj_CountObjects(obj); i < n; i++) objects.push(api.FPDFFormObj_GetObject(obj, i));
      } else if (type === 1 || type === 2) { // FPDF_PAGEOBJ_TEXT or FPDF_PAGEOBJ_PATH
        recolor(obj, api.FPDFPageObj_GetFillColor, api.FPDFPageObj_SetFillColor);
        recolor(obj, api.FPDFPageObj_GetStrokeColor, api.FPDFPageObj_SetStrokeColor);
      }
    }
  } finally {
    api.free(scratch);
  }

  function recolor(obj, read, write) {
    if (!read(obj, scratch, scratch + 4, scratch + 8, scratch + 12)) return;
    const [r, g, b, a] = new Uint32Array(Pdfium.memory.buffer, scratch, 4);
    const sum = Math.min(r, g, b) + Math.max(r, g, b);
    const target = samples[sum];
    const span = Math.min(sum, 510 - sum);
    const scale = span ? Math.min(target, 510 - target) / span : 0;
    const channel = c => Math.min(255, Math.max(0, Math.round((target + (2 * c - sum) * scale) / 2)));
    write(obj, channel(r), channel(g), channel(b), a);
  }
}

function _renderPageWithFonts(params, fonts) {
  const {
    docHandle,
    pageIndex,
    x = 0,
    y = 0,
    width = 800,
    height = 600,
    fullWidth = width,
    fullHeight = height,
    backgroundColor,
    rotation,
    annotationRenderingMode = 0,
    flags = 0,
    formHandle,
  } = params;

  let pageHandle = 0;
  let bufferPtr = 0;
  let bitmap = 0;

  try {
    pageHandle = Pdfium.wasmExports.FPDF_LoadPage(docHandle, pageIndex);
    if (!pageHandle) {
      throw new Error(`Failed to load page ${pageIndex} from document ${docHandle}`);
    }

    const bufferSize = width * height * 4;
    bufferPtr = Pdfium.wasmExports.malloc(bufferSize);
    if (!bufferPtr) {
      throw new Error('Failed to allocate memory for rendering');
    }
    const FPDFBitmap_BGRA = 4;
    bitmap = Pdfium.wasmExports.FPDFBitmap_CreateEx(width, height, FPDFBitmap_BGRA, bufferPtr, width * 4);
    if (!bitmap) {
      throw new Error('Failed to create bitmap for rendering');
    }

    Pdfium.wasmExports.FPDFBitmap_FillRect(bitmap, 0, 0, width, height, backgroundColor);

    const FPDF_ANNOT = 1;
    const PdfAnnotationRenderingMode_none = 0;
    const PdfAnnotationRenderingMode_annotationAndForms = 2;
    const premultipliedAlpha = 0x80000000;

    const pdfiumFlags =
      (flags & 0xffff) | (annotationRenderingMode !== PdfAnnotationRenderingMode_none ? FPDF_ANNOT : 0);
    if (params.toneCurve) applyToneCurve(pageHandle, params.toneCurve, params.preserveVectorArtwork);
    Pdfium.wasmExports.FPDF_RenderPageBitmap(bitmap, pageHandle, -x, -y, fullWidth, fullHeight, rotation, pdfiumFlags);

    if (formHandle && annotationRenderingMode == PdfAnnotationRenderingMode_annotationAndForms) {
      Pdfium.wasmExports.FPDF_FFLDraw(
        formHandle,
        bitmap,
        pageHandle,
        -x,
        -y,
        fullWidth,
        fullHeight,
        rotation,
        pdfiumFlags,
      );
    }
    const src = new Uint8Array(Pdfium.memory.buffer, bufferPtr, bufferSize);
    if (params.invert) {
      for (let i = 0; i < src.length; i += 4) {
        src[i] ^= 255;
        src[i + 1] ^= 255;
        src[i + 2] ^= 255;
      }
    }
    // The internal display hint is used only when Flutter does not need the raw pixels for resizing.
    // Keep transparent/premultiplied images on the established raw path to preserve their alpha semantics.
    const useBitmap = (flags & 0x40000000) && !(flags & premultipliedAlpha) && (backgroundColor >>> 24) === 255;
    const imageBitmap = useBitmap ? _createImageBitmapFromBgra(src, width, height) : null;
    let copiedBuffer = null;
    if (!imageBitmap) {
      copiedBuffer = new ArrayBuffer(bufferSize);
      const dest = new Uint8Array(copiedBuffer);
      if (flags & premultipliedAlpha) {
        for (let i = 0; i < src.length; i += 4) {
          const a = src[i + 3];
          dest[i] = (src[i] * a + 128) >> 8;
          dest[i + 1] = (src[i + 1] * a + 128) >> 8;
          dest[i + 2] = (src[i + 2] * a + 128) >> 8;
          dest[i + 3] = a;
        }
      } else {
        dest.set(src);
      }
    }

    return {
      result: {
        imageData: copiedBuffer,
        imageBitmap: imageBitmap,
        width: width,
        height: height,
        missingFonts: fonts,
      },
      transfer: imageBitmap ? [imageBitmap] : [copiedBuffer],
    };
  } finally {
    if (pageHandle) Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    if (bitmap) Pdfium.wasmExports.FPDFBitmap_Destroy(bitmap);
    if (bufferPtr) Pdfium.wasmExports.free(bufferPtr);
  }
}

/**
 * Converts PDFium's (non-premultiplied) BGRA output into an ImageBitmap, so the main thread can hand it to the
 * renderer without touching pixels (`ui_web.createImageFromImageBitmap`). Returns null where OffscreenCanvas is
 * unavailable or the canvas cannot be allocated; callers then fall back to the BGRA buffer.
 * @param {Uint8Array} src BGRA pixels
 * @param {number} width
 * @param {number} height
 * @returns {ImageBitmap|null}
 */
function _createImageBitmapFromBgra(src, width, height) {
  if (typeof OffscreenCanvas === 'undefined' || typeof ImageData === 'undefined') return null;
  try {
    const rgba = new Uint8ClampedArray(width * height * 4);
    const s32 = new Uint32Array(src.buffer, src.byteOffset, width * height);
    const d32 = new Uint32Array(rgba.buffer);
    for (let i = 0; i < d32.length; i++) {
      const p = s32[i];
      d32[i] = (p & 0xff00ff00) | ((p & 0xff) << 16) | ((p >>> 16) & 0xff); // BGRA -> RGBA (little endian)
    }
    const canvas = new OffscreenCanvas(width, height);
    const ctx = canvas.getContext('2d');
    if (!ctx) return null;
    ctx.putImageData(new ImageData(rgba, width, height), 0, 0);
    return canvas.transferToImageBitmap();
  } catch (e) {
    return null;
  }
}

function _memset(ptr, value, num) {
  const buffer = new Uint8Array(Pdfium.memory.buffer, ptr, num);
  for (let i = 0; i < num; i++) {
    buffer[i] = value;
  }
}

function loadStructTree(params) {
  return _withDocumentOperation(params, async (lifetime) => {
    await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
    lifetime.assertOpen();
    const fonts = {};
    return _captureMissingFonts(fonts, () => {
      const api = Pdfium.wasmExports;
      const page = api.FPDF_LoadPage(params.docHandle, params.pageIndex);
      if (!page) throw new Error('Could not load page structure');
      try {
        const tree = api.FPDF_StructTree_GetForPage(page);
        if (!tree) return { roots: null, missingFonts: fonts };
        try {
          return { ...readStructure(api, tree, page, params.detail), missingFonts: fonts };
        } finally {
          api.FPDF_StructTree_Close(tree);
        }
      } finally {
        api.FPDF_ClosePage(page);
      }
    });
  });
}

function readStructure(api, tree, page, detail) {
  const active = new Set();
  function stringValue(getter, elementHandle) {
    const size = getter(elementHandle, 0, 0);
    if (size < 2) return null;
    const ptr = api.malloc(size);
    if (!ptr) throw new Error('Could not allocate structure metadata');
    try {
      if (getter(elementHandle, ptr, size) !== size) throw new Error('Could not read structure metadata');
      return new TextDecoder('utf-16le').decode(new Uint8Array(api.memory.buffer, ptr, size - 2));
    } finally {
      api.free(ptr);
    }
  }

  function element(elementHandle) {
    if (active.size >= 256 || active.has(elementHandle)) throw new Error('Invalid or excessively deep structure tree');
    active.add(elementHandle);
    const children = [];
    const count = api.FPDF_StructElement_CountChildren(elementHandle);
    if (count < 0) throw new Error('Could not enumerate structure children');
    for (let i = 0; i < count; i++) {
      const child = api.FPDF_StructElement_GetChildAtIndex(elementHandle, i);
      children.push(child ? element(child) : api.FPDF_StructElement_GetChildMarkedContentID(elementHandle, i));
    }
    active.delete(elementHandle);
    return {
      type: stringValue(api.FPDF_StructElement_GetType, elementHandle) ?? '',
      actualText: stringValue(api.FPDF_StructElement_GetActualText, elementHandle),
      altText: stringValue(api.FPDF_StructElement_GetAltText, elementHandle),
      language: stringValue(api.FPDF_StructElement_GetLang, elementHandle),
      children,
    };
  }

  const roots = [], objects = [], chars = [];
  const rootCount = api.FPDF_StructTree_CountChildren(tree);
  if (rootCount < 0) throw new Error('Could not enumerate structure roots');
  for (let i = 0; i < rootCount; i++) {
    const root = api.FPDF_StructTree_GetChildAtIndex(tree, i);
    if (root) roots.push(element(root));
  }
  if (detail === 'hierarchy' || !roots.length) return { roots, objects, chars };

  const indices = new Map();
  function visit(objectHandle, parent, depth) {
    if (!objectHandle || depth > 256 || indices.has(objectHandle)) throw new Error('Could not identify a unique page object occurrence');
    const index = objects.length;
    indices.set(objectHandle, index);
    objects.push([parent, api.FPDFPageObj_GetMarkedContentID(objectHandle)]);
    if (api.FPDFPageObj_GetType(objectHandle) === 5) { // FPDF_PAGEOBJ_FORM
      const count = api.FPDFFormObj_CountObjects(objectHandle);
      if (count < 0) throw new Error('Could not enumerate Form objects');
      for (let i = 0; i < count; i++) visit(api.FPDFFormObj_GetObject(objectHandle, i), index, depth + 1);
    }
  }
  const count = api.FPDFPage_CountObjects(page);
  if (count < 0) throw new Error('Could not enumerate page objects');
  for (let i = 0; i < count; i++) visit(api.FPDFPage_GetObject(page, i), -1, 0);
  const textPage = api.FPDFText_LoadPage(page);
  if (!textPage) throw new Error('Could not load page text');
  let box = 0;
  try {
    if (detail === 'textAndRects') {
      box = api.malloc(32);
      if (!box) throw new Error('Could not allocate character box');
    }
    const length = api.FPDFText_CountChars(textPage);
    if (length < 0) throw new Error('Could not read page text');
    for (let i = 0; i < length; i++) {
      const objectHandle = api.FPDFText_GetTextObject(textPage, i);
      const index = objectHandle ? indices.get(objectHandle) : -1;
      if (index === undefined) throw new Error('Unrecognized text object');
      const hasBox = box && api.FPDFText_GetCharBox(textPage, i, box, box + 16, box + 24, box + 8);
      chars.push([index, api.FPDFText_GetUnicode(textPage, i), api.FPDFText_IsGenerated(textPage, i) === 1,
        hasBox ? Array.from(new Float64Array(api.memory.buffer, box, 4)) : null]);
    }
  } finally {
    if (box) api.free(box);
    api.FPDFText_ClosePage(textPage);
  }
  return { roots, objects, chars };
}

/**
 *
 * @param {{pageIndex: number, docHandle: number}} params
 * @returns {{fullText: string, charRects: number[][], missingFonts: FontQueries}}
 */
function loadText(params) {
  return _withDocumentOperation(params, (lifetime) => _loadText(params, lifetime));
}

async function _loadText(params, lifetime) {
  const { pageIndex, docHandle } = params;
  await _ensurePageAvailable(docHandle, pageIndex, lifetime);
  lifetime.assertOpen();
  const fonts = {};
  return _captureMissingFonts(fonts, () => _loadTextWithFonts(params, fonts));
}

function _loadTextWithFonts(params, fonts) {
  const { pageIndex, docHandle } = params;
  const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(docHandle, pageIndex);
  const textPage = Pdfium.wasmExports.FPDFText_LoadPage(pageHandle);
  if (textPage == null) return { fullText: '' };

  const count = Pdfium.wasmExports.FPDFText_CountChars(textPage);
  let fullText = '';

  const rectBuffer = Pdfium.wasmExports.malloc(8 * 4); // double[4]
  const rect = new Float64Array(Pdfium.memory.buffer, rectBuffer, 4);
  let charRects = [];
  for (let i = 0; i < count; i++) {
    fullText += String.fromCodePoint(Pdfium.wasmExports.FPDFText_GetUnicode(textPage, i));
    Pdfium.wasmExports.FPDFText_GetCharBox(
      textPage,
      i,
      rectBuffer, // L
      rectBuffer + 8 * 2, // R
      rectBuffer + 8 * 3, // B
      rectBuffer + 8 // T
    );
    charRects.push(Array.from(rect));
  }
  Pdfium.wasmExports.free(rectBuffer);

  Pdfium.wasmExports.FPDFText_ClosePage(textPage);
  Pdfium.wasmExports.FPDF_ClosePage(pageHandle);

  return { fullText, charRects, missingFonts: fonts };
}

// Page objects belong to the loaded page. Keep only index paths between requests.
function withImagePage(params, operation, unavailable) {
  return _withDocumentOperation(params, async (lifetime) => {
    const { docHandle, pageIndex } = params;
    await _ensurePageAvailable(docHandle, pageIndex, lifetime);
    lifetime.assertOpen();
    const api = Pdfium.wasmExports;
    const page = api.FPDF_LoadPage(docHandle, pageIndex);
    if (!page) return unavailable;
    let scratch = 0;
    try {
      scratch = api.malloc(32); // Largest output is an FS_QUADPOINTSF (8 floats).
      if (!scratch) return unavailable;
      return operation(api, page, scratch);
    } finally {
      if (scratch) api.free(scratch);
      api.FPDF_ClosePage(page);
    }
  });
}

function listPageImages(params) {
  return withImagePage(params, (api, page, scratch) => {
    const images = [];
    const intersect = (a, b) => [
      Math.max(a[0], b[0]),
      Math.min(a[1], b[1]),
      Math.min(a[2], b[2]),
      Math.max(a[3], b[3]),
    ];
    function applyClipPath(obj, matrices, clip) {
      const clipPath = api.FPDFPageObj_GetClipPath(obj);
      if (!clipPath) return clip;
      const pathCount = api.FPDFClipPath_CountPaths(clipPath);
      if (pathCount <= 0) return clip;
      let result = clip;
      for (let i = 0; i < pathCount; i++) {
        const segCount = api.FPDFClipPath_CountPathSegments(clipPath, i);
        if (segCount <= 0) continue;
        let left = Infinity, top = -Infinity, right = -Infinity, bottom = Infinity;
        let hasPoint = false;
        for (let j = 0; j < segCount; j++) {
          const seg = api.FPDFClipPath_GetPathSegment(clipPath, i, j);
          if (!seg || !api.FPDFPathSegment_GetPoint(seg, scratch, scratch + 4)) continue;
          const pt = new Float32Array(Pdfium.memory.buffer, scratch, 2);
          let x = pt[0], y = pt[1];
          for (const [a, b, c, d, e, f] of matrices) {
            [x, y] = [a * x + c * y + e, b * x + d * y + f];
          }
          if (x < left) left = x;
          if (x > right) right = x;
          if (y < bottom) bottom = y;
          if (y > top) top = y;
          hasPoint = true;
        }
        if (hasPoint) {
          result = intersect(result, [left, top, right, bottom]);
        }
      }
      return result;
    }

    let initialClip = [-Infinity, Infinity, Infinity, -Infinity];
    if (api.FPDF_GetPageBoundingBox(page, scratch)) {
      const rect = new Float32Array(Pdfium.memory.buffer, scratch, 4);
      initialClip = [rect[0], rect[1], rect[2], rect[3]];
    }

    function visit(obj, path, matrices, clip) {
      if (!obj) return;
      const type = api.FPDFPageObj_GetType(obj);
      if (type === 5 && path.length < 32) { // FPDF_PAGEOBJ_FORM
        if (!api.FPDFPageObj_GetMatrix(obj, scratch)) return;
        const matrix = Array.from(new Float32Array(Pdfium.memory.buffer, scratch, 6));
        const formClip = applyClipPath(obj, matrices, clip);
        const parents = [matrix, ...matrices];
        const count = api.FPDFFormObj_CountObjects(obj);
        for (let i = 0; i < count; i++) visit(api.FPDFFormObj_GetObject(obj, i), [...path, i], parents, formClip);
      } else if (type === 3) { // FPDF_PAGEOBJ_IMAGE
        if (!api.FPDFImageObj_GetImagePixelSize(obj, scratch, scratch + 4)) return;
        const [width, height] = new Uint32Array(Pdfium.memory.buffer, scratch, 2);
        if (!width || !height || !api.FPDFPageObj_GetRotatedBounds(obj, scratch)) return;
        const quad = new Float32Array(Pdfium.memory.buffer, scratch, 8);
        const xs = [], ys = [];
        for (let i = 0; i < 8; i += 2) {
          let x = quad[i], y = quad[i + 1];
          for (const [a, b, c, d, e, f] of matrices) {
            [x, y] = [a * x + c * y + e, b * x + d * y + f];
          }
          xs.push(x);
          ys.push(y);
        }
        const bounds = [Math.min(...xs), Math.max(...ys), Math.max(...xs), Math.min(...ys)];
        let transform = null;
        if (api.FPDFPageObj_GetMatrix(obj, scratch)) {
          let [a, b, c, d, e, f] = new Float32Array(Pdfium.memory.buffer, scratch, 6);
          for (const [fa, fb, fc, fd, fe, ff] of matrices) {
            [a, b, c, d, e, f] = [
              fa * a + fc * b,
              fb * a + fd * b,
              fa * c + fc * d,
              fb * c + fd * d,
              fa * e + fc * f + fe,
              fb * e + fd * f + ff,
            ];
          }
          transform = [a, b, c, d, e, f];
        }
        const effectiveClip = applyClipPath(obj, matrices, clip);
        const clipped = intersect(bounds, effectiveClip);
        const clippedBounds = clipped[0] >= clipped[2] || clipped[1] <= clipped[3] ? null : clipped;
        images.push({ path, width, height, bounds, clippedBounds, transform });
      }
    }
    const count = api.FPDFPage_CountObjects(page);
    for (let i = 0; i < count; i++) visit(api.FPDFPage_GetObject(page, i), [i], [], initialClip);
    return { images };
  }, { images: [] });
}

function decodePageImage(params) {
  return withImagePage(params, (api, page, scratch) => {
    const { path } = params;
    let obj = api.FPDFPage_GetObject(page, path[0]);
    for (const index of path.slice(1)) {
      if (!obj || api.FPDFPageObj_GetType(obj) !== 5) return {};
      obj = api.FPDFFormObj_GetObject(obj, index);
    }
    if (!obj || api.FPDFPageObj_GetType(obj) !== 3 || !api.FPDFImageObj_GetImagePixelSize(obj, scratch, scratch + 4)) return {};
    const sizes = new Uint32Array(Pdfium.memory.buffer, scratch, 2);
    if (sizes[0] !== params.width || sizes[1] !== params.height) return {};
    const bitmap = api.FPDFImageObj_GetBitmap(obj);
    if (!bitmap) return {};
    try {
      const format = api.FPDFBitmap_GetFormat(bitmap);
      const bytesPerPixel = [0, 1, 3, 4, 4, 4][format];
      const width = api.FPDFBitmap_GetWidth(bitmap), height = api.FPDFBitmap_GetHeight(bitmap);
      const stride = api.FPDFBitmap_GetStride(bitmap);
      const ptr = api.FPDFBitmap_GetBuffer(bitmap) >>> 0;
      const rowBytes = width * bytesPerPixel;
      const memory = new Uint8Array(Pdfium.memory.buffer);
      if (!bytesPerPixel || !ptr || width <= 0 || height <= 0 || stride < rowBytes ||
          ptr + (height - 1) * stride + rowBytes > memory.length) return {};
      const pixels = new Uint8Array(height * rowBytes);
      for (let y = 0; y < height; y++) {
        const start = ptr + y * stride;
        pixels.set(memory.subarray(start, start + rowBytes), y * rowBytes);
      }
      return { result: { width, height, format, pixels }, transfer: [pixels.buffer] };
    } finally {
      api.FPDFBitmap_Destroy(bitmap);
    }
  }, {});
}

/**
 * @typedef {{rects: number[][], dest: url: string}} PdfUrlLink
 * @typedef {{rects: number[][], dest: PdfDest}} PdfDestLink
 */

/**
 * @param {{docHandle: number, pageIndex: number, enableAutoLinkDetection: boolean}} params
 * @returns {{links: Array<PdfUrlLink|PdfDestLink>}}
 */
function loadLinks(params) {
  return _withDocumentOperation(params, (lifetime) => _loadLinks(params, lifetime));
}

async function _loadLinks(params, lifetime) {
  await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
  lifetime.assertOpen();
  const links = [..._loadAnnotLinks(params), ...(params.enableAutoLinkDetection ? _loadWebLinks(params) : [])];
  return {
    links: links,
  };
}

/**
 * @param {{docHandle: number, pageIndex: number, enableAutoLinkDetection: boolean}} params
 * @returns {Array<PdfUrlLink>}
 */
function _loadWebLinks(params) {
  const { pageIndex, docHandle } = params;
  const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(docHandle, pageIndex);
  const textPage = Pdfium.wasmExports.FPDFText_LoadPage(pageHandle);
  if (textPage == null) return [];
  const linkPage = Pdfium.wasmExports.FPDFLink_LoadWebLinks(textPage);
  if (linkPage == null) return [];

  const links = [];
  const count = Pdfium.wasmExports.FPDFLink_CountWebLinks(linkPage);
  const rectBuffer = Pdfium.wasmExports.malloc(8 * 4); // double[4]
  for (let i = 0; i < count; i++) {
    const rectCount = Pdfium.wasmExports.FPDFLink_CountRects(linkPage, i);
    const rects = [];
    for (let j = 0; j < rectCount; j++) {
      Pdfium.wasmExports.FPDFLink_GetRect(linkPage, i, j, rectBuffer, rectBuffer + 8, rectBuffer + 16, rectBuffer + 24);
      rects.push(Array.from(new Float64Array(Pdfium.memory.buffer, rectBuffer, 4)));
    }
    links.push({
      rects: rects,
      url: _getLinkUrl(linkPage, i),
    });
  }
  Pdfium.wasmExports.free(rectBuffer);
  Pdfium.wasmExports.FPDFLink_CloseWebLinks(linkPage);
  Pdfium.wasmExports.FPDFText_ClosePage(textPage);
  Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
  return links;
}

/**
 * @param {number} linkPage
 * @param {number} linkIndex
 * @returns {string}
 */
function _getLinkUrl(linkPage, linkIndex) {
  const urlLength = Pdfium.wasmExports.FPDFLink_GetURL(linkPage, linkIndex, null, 0);
  const urlBuffer = Pdfium.wasmExports.malloc(urlLength * 2);
  Pdfium.wasmExports.FPDFLink_GetURL(linkPage, linkIndex, urlBuffer, urlLength);
  const url = StringUtils.utf16BytesToString(new Uint8Array(Pdfium.memory.buffer, urlBuffer, urlLength * 2));
  Pdfium.wasmExports.free(urlBuffer);
  return url;
}

/**
 * @param {{docHandle: number, pageIndex: number}} params
 * @returns {Array<PdfDestLink|PdfUrlLink>}
 */
function _loadAnnotLinks(params) {
  const { pageIndex, docHandle } = params;
  const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(docHandle, pageIndex);
  const count = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle);
  const rectF = Pdfium.wasmExports.malloc(4 * 4);
  const links = [];
  for (let i = 0; i < count; i++) {
    const annot = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, i);
    Pdfium.wasmExports.FPDFAnnot_GetRect(annot, rectF);
    const [l, t, r, b] = new Float32Array(Pdfium.memory.buffer, rectF, 4);
    const rect = [l, t > b ? t : b, r, t > b ? b : t];

    const annotation = _getAnnotationContent(annot);

    const dest = _processAnnotDest(annot, docHandle);
    if (dest) {
      links.push({
        rects: [rect],
        dest: _pdfDestFromDest(dest, docHandle),
        annotation: annotation,
      });
    } else {
      const url = _processAnnotLink(annot, docHandle);
      if (url || annotation) {
        links.push({
          rects: [rect],
          url: url,
          annotation: annotation,
        });
      }
    }
    Pdfium.wasmExports.FPDFPage_CloseAnnot(annot);
  }
  Pdfium.wasmExports.free(rectF);
  Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
  return links;
}

/**
 * @typedef {{title: string|null, content: string|null, modificationDate: string|null, creationDate: string|null, subject: string|null}} PdfAnnotationContent
 */

/**
 * Get annotation content with all metadata fields
 * @param {number} annot Annotation handle
 * @returns {PdfAnnotationContent|null} Annotation object or null if no content
 */
function _getAnnotationContent(annot) {
  const title = _getAnnotField('T', annot); // Title (Author)
  const content = _getAnnotField('Contents', annot); // Content
  const modDate = _getAnnotField('M', annot); // Modification date
  const creationDate = _getAnnotField('CreationDate', annot); // Creation date
  const subject = _getAnnotField('Subj', annot); // Subject
  if (!title && !content && !modDate && !creationDate && !subject) {
    return null;
  }

  return {
    title: title,
    content: content,
    modificationDate: modDate,
    creationDate: creationDate,
    subject: subject,
  };
}

/**
 * Helper function to get annotation field value
 * @param {string} fieldName PDF annotation field name
 * @returns {string|null}
 */
function _getAnnotField(fieldName, annot) {
  const key = StringUtils.allocateUTF8(fieldName);
  try {
    const length = Pdfium.wasmExports.FPDFAnnot_GetStringValue(annot, key, null, 0);
    if (length <= 0) return null;

    const buffer = Pdfium.wasmExports.malloc(length * 2);
    try {
      Pdfium.wasmExports.FPDFAnnot_GetStringValue(annot, key, buffer, length);
      const value = StringUtils.utf16BytesToString(new Uint8Array(Pdfium.memory.buffer, buffer, length * 2));
      return value && value.trim() !== '' ? value : null;
    } finally {
      Pdfium.wasmExports.free(buffer);
    }
  } finally {
    StringUtils.freeUTF8(key);
  }
}

const FPDF_ANNOT_TEXT = 1;
const FPDF_ANNOT_FREETEXT = 3;
const FPDF_ANNOT_SQUARE = 5;
const FPDF_ANNOT_CIRCLE = 6;
const FPDF_ANNOT_HIGHLIGHT = 9;
const FPDF_ANNOT_UNDERLINE = 10;
const FPDF_ANNOT_SQUIGGLY = 11;
const FPDF_ANNOT_STRIKEOUT = 12;
const FPDF_ANNOT_STAMP = 13;
const FPDF_ANNOT_INK = 15;
const FPDF_ANNOT_APPEARANCEMODE_NORMAL = 0;
const FPDFANNOT_COLORTYPE_COLOR = 0;
const FPDFANNOT_COLORTYPE_INTERIORCOLOR = 1;
const FPDF_ANNOT_FLAG_PRINT = 1 << 2;
const FPDF_ANNOT_FLAG_NOVIEW = 1 << 5;
const FPDF_OBJECT_ARRAY = 5;
const FPDF_OBJECT_DICTIONARY = 6;
const FPDF_PAGEOBJ_PATH = 2;
const FPDF_PAGEOBJ_IMAGE = 3;
const FPDF_FONT_TYPE1 = 1;
const FPDF_FONT_TRUETYPE = 2;

const FREETEXT_APPEARANCE_KEY = 'pdfrx:FreeTextAppearance';
const FREETEXT_FLAGS_KEY = 'pdfrx:Flags';
const FREETEXT_COLOR_KEY = 'pdfrx:Color';
const FREETEXT_INTERIOR_COLOR_KEY = 'pdfrx:InteriorColor';
const FREETEXT_TEXT_COLOR_KEY = 'pdfrx:TextColor';
const FREETEXT_FONT_SIZE_KEY = 'pdfrx:FontSize';
const FREETEXT_FONT_FACE_KEY = 'pdfrx:FontFace';
const FREETEXT_ALIGN_KEY = 'pdfrx:TextAlign';
const FREETEXT_VERTICAL_ALIGN_KEY = 'pdfrx:TextVerticalAlign';
const FREETEXT_RUNS_KEY = 'pdfrx:FreeTextRuns';

function _generateUniqueFreeTextNm(pageHandle) {
  const existing = new Set();
  const count = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle);
  for (let i = 0; i < count; i++) {
    const candidate = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, i);
    if (!candidate) continue;
    try {
      const nm = _getAnnotStringFieldRaw('NM', candidate);
      if (nm) existing.add(nm);
    } finally {
      Pdfium.wasmExports.FPDFPage_CloseAnnot(candidate);
    }
  }
  while (true) {
    let hex;
    if (typeof crypto !== 'undefined' && typeof crypto.getRandomValues === 'function') {
      const bytes = new Uint8Array(8);
      crypto.getRandomValues(bytes);
      hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
    } else {
      hex =
        Math.floor(Math.random() * 0x100000000)
          .toString(16)
          .padStart(8, '0') +
        Math.floor(Math.random() * 0x100000000)
          .toString(16)
          .padStart(8, '0');
    }
    const candidate = `pdfrx-ft-${hex}`;
    if (!existing.has(candidate) && !existing.has(`${candidate}:appearance`)) {
      return candidate;
    }
  }
}

function _hasAnnotKeyOfType(annot, key, expectedType) {
  const keyPtr = StringUtils.allocateUTF8(key);
  try {
    return (
      Boolean(Pdfium.wasmExports.FPDFAnnot_HasKey(annot, keyPtr)) &&
      Pdfium.wasmExports.FPDFAnnot_GetValueType(annot, keyPtr) === expectedType
    );
  } finally {
    StringUtils.freeUTF8(keyPtr);
  }
}

function _extractImageObjRgba(docHandle, pageHandle, obj, scale, advance) {
  const w = Pdfium.wasmExports;
  let bmp =
    typeof w.FPDFImageObj_GetRenderedBitmap === 'function'
      ? w.FPDFImageObj_GetRenderedBitmap(docHandle, pageHandle, obj)
      : 0;
  if (!bmp) bmp = w.FPDFImageObj_GetBitmap(obj);
  if (!bmp) return null;
  try {
    const width = w.FPDFBitmap_GetWidth(bmp);
    const height = w.FPDFBitmap_GetHeight(bmp);
    const stride = w.FPDFBitmap_GetStride(bmp);
    const format = w.FPDFBitmap_GetFormat(bmp);
    const bufPtr = w.FPDFBitmap_GetBuffer(bmp);
    if (width <= 0 || height <= 0 || stride <= 0 || !bufPtr) return null;
    const src = new Uint8Array(Pdfium.memory.buffer, bufPtr, stride * height);
    const rgba = new Uint8Array(width * height * 4);
    for (let y = 0; y < height; y++) {
      const rowSrc = y * stride;
      const rowDst = y * width * 4;
      for (let x = 0; x < width; x++) {
        const dstIdx = rowDst + x * 4;
        if (format === 4 || format === 5) {
          const s = rowSrc + x * 4;
          rgba[dstIdx] = src[s + 2];
          rgba[dstIdx + 1] = src[s + 1];
          rgba[dstIdx + 2] = src[s];
          rgba[dstIdx + 3] = src[s + 3];
        } else if (format === 3) {
          const s = rowSrc + x * 4;
          rgba[dstIdx] = src[s + 2];
          rgba[dstIdx + 1] = src[s + 1];
          rgba[dstIdx + 2] = src[s];
          rgba[dstIdx + 3] = 255;
        } else if (format === 2) {
          const s = rowSrc + x * 3;
          rgba[dstIdx] = src[s + 2];
          rgba[dstIdx + 1] = src[s + 1];
          rgba[dstIdx + 2] = src[s];
          rgba[dstIdx + 3] = 255;
        } else if (format === 1) {
          const v = src[rowSrc + x];
          rgba[dstIdx] = v;
          rgba[dstIdx + 1] = v;
          rgba[dstIdx + 2] = v;
          rgba[dstIdx + 3] = 255;
        } else {
          return null;
        }
      }
    }
    return { width, height, scale, pixels: rgba, ...(advance != null ? { advance } : {}) };
  } finally {
    w.FPDFBitmap_Destroy(bmp);
  }
}

function _readAnnotBorderWidth(pageHandle, annot, defaultWidth) {
  const w = Pdfium.wasmExports;
  if (_hasAnnotKeyOfType(annot, 'BS', FPDF_OBJECT_DICTIONARY)) {
    if (w.FPDFAnnot_GetObjectCount(annot) === 0) {
      _forceAnnotAppearances(pageHandle);
    }
    const swPtr = w.malloc(4);
    try {
      const objCount = w.FPDFAnnot_GetObjectCount(annot);
      for (let i = 0; i < objCount; i++) {
        const obj = w.FPDFAnnot_GetObject(annot, i);
        if (obj && w.FPDFPageObj_GetType(obj) === FPDF_PAGEOBJ_PATH && w.FPDFPageObj_GetStrokeWidth(obj, swPtr)) {
          return new Float32Array(Pdfium.memory.buffer, swPtr, 1)[0];
        }
      }
    } finally {
      w.free(swPtr);
    }
  }
  const borderPtr = w.malloc(12);
  try {
    const ok = w.FPDFAnnot_GetBorder(annot, borderPtr, borderPtr + 4, borderPtr + 8);
    return ok ? new Float32Array(Pdfium.memory.buffer, borderPtr, 3)[2] : defaultWidth;
  } finally {
    w.free(borderPtr);
  }
}
/** @type {Map<number, Map<string, number>>} */
const _freeTextFontsByDocument = new Map();

function _extractSingleFontFromTtcIfNeeded(data) {
  if (data.byteLength < 16) return data;
  if (data[0] !== 0x74 || data[1] !== 0x74 || data[2] !== 0x63 || data[3] !== 0x66) return data;
  const view = new DataView(data.buffer, data.byteOffset, data.byteLength);
  const numFonts = view.getUint32(8, false);
  if (numFonts < 1) return data;
  const fontOffset = view.getUint32(12, false);
  if (fontOffset + 12 > data.byteLength) return data;
  const numTables = view.getUint16(fontOffset + 4, false);
  if (fontOffset + 12 + numTables * 16 > data.byteLength) return data;

  let totalSize = 12 + numTables * 16;
  for (let i = 0; i < numTables; i++) {
    const rec = fontOffset + 12 + i * 16;
    const tableOffset = view.getUint32(rec + 8, false);
    const tableLength = view.getUint32(rec + 12, false);
    if (tableOffset + tableLength > data.byteLength) return data;
    totalSize += (tableLength + 3) & ~3;
  }

  const out = new Uint8Array(totalSize);
  const outView = new DataView(out.buffer);
  out.set(data.subarray(fontOffset, fontOffset + 12), 0);
  let writePos = 12 + numTables * 16;
  for (let i = 0; i < numTables; i++) {
    const srcRec = fontOffset + 12 + i * 16;
    const dstRec = 12 + i * 16;
    const tableOffset = view.getUint32(srcRec + 8, false);
    const tableLength = view.getUint32(srcRec + 12, false);
    out.set(data.subarray(srcRec, srcRec + 8), dstRec);
    outView.setUint32(dstRec + 8, writePos, false);
    outView.setUint32(dstRec + 12, tableLength, false);
    out.set(data.subarray(tableOffset, tableOffset + tableLength), writePos);
    writePos += (tableLength + 3) & ~3;
  }
  return out;
}

function _loadFreeTextFont(docHandle, face) {
  if (!face) return 0;
  let fonts = _freeTextFontsByDocument.get(docHandle);
  if (!fonts) {
    fonts = new Map();
    _freeTextFontsByDocument.set(docHandle, fonts);
  }
  if (fonts.has(face)) return fonts.get(face);
  const cached = pdfFontMapper?.cachedFontsByFace[face] ?? pdfFontMapper?.aliases[face]?.font;
  const rawData = cached?.data;
  if (!rawData || rawData.byteLength === 0) return 0;
  const data = _extractSingleFontFromTtcIfNeeded(rawData);
  const w = Pdfium.wasmExports;
  const ptr = w.malloc(data.byteLength);
  if (!ptr) return 0;
  let font = 0;
  try {
    new Uint8Array(Pdfium.memory.buffer, ptr, data.byteLength).set(data);
    const isOtf =
      data.byteLength >= 4 && data[0] === 0x4f && data[1] === 0x54 && data[2] === 0x54 && data[3] === 0x4f;
    const primaryType = isOtf ? FPDF_FONT_TYPE1 : FPDF_FONT_TRUETYPE;
    const fallbackType = isOtf ? FPDF_FONT_TRUETYPE : FPDF_FONT_TYPE1;
    font = w.FPDFText_LoadFont(docHandle, ptr, data.byteLength, primaryType, 1);
    if (!font) {
      font = w.FPDFText_LoadFont(docHandle, ptr, data.byteLength, fallbackType, 1);
    }
  } finally {
    w.free(ptr);
  }
  if (font) fonts.set(face, font);
  return font;
}

function _closeFreeTextFonts(docHandle) {
  const fonts = _freeTextFontsByDocument.get(docHandle);
  if (!fonts) return;
  for (const font of fonts.values()) {
    Pdfium.wasmExports.FPDFFont_Close(font);
  }
  _freeTextFontsByDocument.delete(docHandle);
}

function _argbToHex(color) {
  return '#' + (color >>> 0).toString(16).padStart(8, '0');
}

function _hexToArgb(value) {
  if (!value || !value.startsWith('#')) return null;
  const hex = value.slice(1);
  if (hex.length === 8) {
    const parsed = Number.parseInt(hex, 16);
    return Number.isFinite(parsed) ? (parsed >>> 0) : null;
  }
  if (hex.length === 6) {
    const parsed = Number.parseInt(hex, 16);
    return Number.isFinite(parsed) ? ((0xff000000 | parsed) >>> 0) : null;
  }
  return null;
}

function _parseDefaultAppearance(da) {
  if (!da) return { fontSize: null, textColor: null, fontFace: null };
  let fontSize = null;
  let fontFace = null;
  let textColor = null;
  const tfMatch = /\/([^\s/]+)\s+([0-9]+(?:\.[0-9]+)?)\s+Tf/.exec(da);
  if (tfMatch) {
    if (tfMatch[1]) fontFace = tfMatch[1];
    const parsedSize = Number.parseFloat(tfMatch[2]);
    if (Number.isFinite(parsedSize) && parsedSize > 0) fontSize = parsedSize;
  }
  const rgbMatch = /([0-9]*\.?[0-9]+)\s+([0-9]*\.?[0-9]+)\s+([0-9]*\.?[0-9]+)\s+rg\b/.exec(da);
  if (rgbMatch) {
    const r = Math.round(Math.min(1, Math.max(0, Number.parseFloat(rgbMatch[1]) || 0)) * 255);
    const g = Math.round(Math.min(1, Math.max(0, Number.parseFloat(rgbMatch[2]) || 0)) * 255);
    const b = Math.round(Math.min(1, Math.max(0, Number.parseFloat(rgbMatch[3]) || 0)) * 255);
    textColor = (((0xff << 24) | (r << 16) | (g << 8) | b) >>> 0);
  } else {
    const grayMatch = /([0-9]*\.?[0-9]+)\s+g\b/.exec(da);
    if (grayMatch) {
      const v = Math.round(Math.min(1, Math.max(0, Number.parseFloat(grayMatch[1]) || 0)) * 255);
      textColor = (((0xff << 24) | (v << 16) | (v << 8) | v) >>> 0);
    }
  }
  return { fontSize, textColor, fontFace };
}

function _formatDefaultAppearance(data) {
  const fontSize = data.fontSize > 0 ? data.fontSize : 12.0;
  const tc = data.textColor != null ? (data.textColor >>> 0) : 0xff000000;
  const r = (((tc >>> 16) & 0xff) / 255.0).toFixed(4);
  const g = (((tc >>> 8) & 0xff) / 255.0).toFixed(4);
  const b = ((tc & 0xff) / 255.0).toFixed(4);
  return `/Helv ${fontSize.toFixed(2)} Tf ${r} ${g} ${b} rg`;
}

function _findCompanionStampIndex(pageHandle, freeTextNm) {
  const count = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle);
  for (let i = 0; i < count; i++) {
    const candidate = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, i);
    if (!candidate) continue;
    try {
      if (_getAnnotStringFieldRaw(FREETEXT_APPEARANCE_KEY, candidate) === freeTextNm) {
        return i;
      }
    } finally {
      Pdfium.wasmExports.FPDFPage_CloseAnnot(candidate);
    }
  }
  return -1;
}

function _forceAnnotAppearances(pageHandle) {
  const w = Pdfium.wasmExports;
  const buf = w.malloc(4);
  try {
    const bmp = w.FPDFBitmap_CreateEx(1, 1, 4, buf, 4);
    if (bmp) {
      w.FPDF_RenderPageBitmap(bmp, pageHandle, 0, 0, 1, 1, 0, 1);
      w.FPDFBitmap_Destroy(bmp);
    }
  } finally {
    w.free(buf);
  }
}

function _populateFreeTextCompanionStamp(docHandle, pageHandle, stamp, data, freeTextNm, pendingBitmaps) {
  const w = Pdfium.wasmExports;
  w.FPDFAnnot_SetAP(stamp, FPDF_ANNOT_APPEARANCEMODE_NORMAL, 0);
  while (w.FPDFAnnot_GetObjectCount(stamp) > 0) {
    if (!w.FPDFAnnot_RemoveObject(stamp, 0)) break;
  }

  const [rl, rt, rr, rb] = data.rect;
  const left = Math.min(rl, rr);
  const right = Math.max(rl, rr);
  const top = Math.max(rt, rb);
  const bottom = Math.min(rt, rb);

  const rectPtr = w.malloc(16);
  try {
    new Float32Array(Pdfium.memory.buffer, rectPtr, 4).set([left, top, right, bottom]);
    w.FPDFAnnot_SetRect(stamp, rectPtr);
  } finally {
    w.free(rectPtr);
  }
  w.FPDFAnnot_SetFlags(stamp, data.flags ?? 4);
  _writeAnnotStringField(stamp, 'NM', `${freeTextNm}:appearance`, false);
  _writeAnnotStringField(stamp, FREETEXT_APPEARANCE_KEY, freeTextNm, false);

  const width = Math.max(0, right - left);
  const height = Math.max(0, top - bottom);
  const borderWidth = Math.max(0, data.borderWidth ?? 0);
  const fill = data.interiorColor;
  const stroke = data.color;

  if (fill != null || (stroke != null && borderWidth > 0)) {
    const path = w.FPDFPageObj_CreateNewRect(left, bottom, width, height);
    if (path) {
      if (fill != null) {
        w.FPDFPageObj_SetFillColor(path, (fill >>> 16) & 0xff, (fill >>> 8) & 0xff, fill & 0xff, (fill >>> 24) & 0xff);
      }
      if (stroke != null && borderWidth > 0) {
        w.FPDFPageObj_SetStrokeColor(
          path,
          (stroke >>> 16) & 0xff,
          (stroke >>> 8) & 0xff,
          stroke & 0xff,
          (stroke >>> 24) & 0xff,
        );
        w.FPDFPageObj_SetStrokeWidth(path, borderWidth);
      }
      w.FPDFPath_SetDrawMode(path, fill != null ? 1 : 0, stroke != null && borderWidth > 0 ? 1 : 0);
      if (!w.FPDFAnnot_AppendObject(stamp, path)) {
        w.FPDFPageObj_Destroy(path);
      }
    }
  }

  const content = data.content;
  const prelaidRuns = Array.isArray(data.appearanceRuns) ? data.appearanceRuns : null;
  if ((content && content.length > 0) || (prelaidRuns && prelaidRuns.length > 0)) {
    const fontSize = Math.max(1, data.fontSize ?? 12);
    const textColor = data.textColor != null ? (data.textColor >>> 0) : 0xff000000;
    const lineHeight = fontSize * 1.2;
    const padding = 3.0;
    const linesRuns =
      prelaidRuns ??
      String(content ?? '')
        .replace(/\r\n?/g, '\n')
        .split('\n')
        .map((line) => (line ? [{ text: line, x: 0, fontFace: data.fontFace ?? null }] : []));

    const descent = fontSize * 0.15;
    const contentHeight = linesRuns.length > 0 ? fontSize + (linesRuns.length - 1) * lineHeight + descent : 0;
    const availableHeight = Math.max(0, top - bottom - borderWidth * 2 - padding * 2);
    const verticalOffset =
      data.textVerticalAlign === 'bottom'
        ? Math.max(0, availableHeight - contentHeight)
        : data.textVerticalAlign === 'middle'
          ? Math.max(0, (availableHeight - contentHeight) / 2)
          : 0;

    for (let lineIndex = 0; lineIndex < linesRuns.length; lineIndex++) {
      const runs = linesRuns[lineIndex] || [];
      for (const run of runs) {
        if (run.image) {
          const img = run.image;
          const pixels = img.pixels instanceof Uint8Array ? img.pixels : new Uint8Array(img.pixels);
          const stride = img.width * 4;
          const bgraBuf = w.malloc(stride * img.height);
          const dst = new Uint8Array(Pdfium.memory.buffer, bgraBuf, stride * img.height);
          for (let i = 0; i + 3 < dst.length; i += 4) {
            dst[i] = pixels[i + 2];
            dst[i + 1] = pixels[i + 1];
            dst[i + 2] = pixels[i];
            dst[i + 3] = pixels[i + 3];
          }
          const bmp = w.FPDFBitmap_CreateEx(img.width, img.height, 4, bgraBuf, stride);
          if (!bmp) {
            w.free(bgraBuf);
            continue;
          }
          const imgObj = w.FPDFPageObj_NewImageObj(docHandle);
          const pageArr = w.malloc(4);
          let appended = false;
          try {
            new Int32Array(Pdfium.memory.buffer, pageArr, 1)[0] = pageHandle;
            if (!imgObj || !w.FPDFImageObj_SetBitmap(pageArr, 1, imgObj, bmp)) {
              if (imgObj) w.FPDFPageObj_Destroy(imgObj);
              continue;
            }
            const scale = img.scale || 1;
            const imgW = img.width / scale;
            const imgH = img.height / scale;
            const x = left + borderWidth + padding + (run.x ?? 0);
            const lineTop = top - borderWidth - padding - verticalOffset - lineIndex * lineHeight;
            const mat = w.malloc(24);
            try {
              new Float32Array(Pdfium.memory.buffer, mat, 6).set([imgW, 0, 0, imgH, x, lineTop - imgH]);
              w.FPDFPageObj_SetMatrix(imgObj, mat);
            } finally {
              w.free(mat);
            }
            appended = Boolean(w.FPDFAnnot_AppendObject(stamp, imgObj));
            if (!appended) w.FPDFPageObj_Destroy(imgObj);
          } finally {
            w.free(pageArr);
            if (appended) {
              pendingBitmaps.push({ bmp, buf: bgraBuf });
            } else {
              w.FPDFBitmap_Destroy(bmp);
              w.free(bgraBuf);
            }
          }
          continue;
        }

        if (!run.text) continue;
        const face = run.fontFace ?? data.fontFace ?? null;
        const loadedFont = _loadFreeTextFont(docHandle, face);
        let textObj = 0;
        if (loadedFont) {
          textObj = w.FPDFPageObj_CreateTextObj(docHandle, loadedFont, fontSize);
        } else {
          const fallbackName = StringUtils.allocateUTF8('Helvetica');
          try {
            textObj = w.FPDFPageObj_NewTextObj(docHandle, fallbackName, fontSize);
          } finally {
            StringUtils.freeUTF8(fallbackName);
          }
        }
        if (!textObj) continue;
        const wideText = StringUtils.allocateUTF16(run.text);
        try {
          if (!w.FPDFText_SetText(textObj, wideText)) {
            w.FPDFPageObj_Destroy(textObj);
            continue;
          }
        } finally {
          StringUtils.freeUTF16(wideText);
        }
        w.FPDFPageObj_SetFillColor(
          textObj,
          (textColor >>> 16) & 0xff,
          (textColor >>> 8) & 0xff,
          textColor & 0xff,
          (textColor >>> 24) & 0xff,
        );
        const tx = left + borderWidth + padding + (run.x ?? 0);
        const ty = top - borderWidth - padding - verticalOffset - fontSize - lineIndex * lineHeight;
        w.FPDFPageObj_Transform(textObj, 1, 0, 0, 1, tx, ty);
        if (!w.FPDFAnnot_AppendObject(stamp, textObj)) {
          w.FPDFPageObj_Destroy(textObj);
        }
      }
    }
  }
}

function _readAnnotColor(annot, colorType, subtype) {
  const keyName = colorType === FPDFANNOT_COLORTYPE_INTERIORCOLOR ? 'IC' : 'C';
  if (!_hasAnnotKeyOfType(annot, keyName, FPDF_OBJECT_ARRAY)) {
    return null;
  }
  const w = Pdfium.wasmExports;
  const rgbaPtr = w.malloc(16);
  try {
    const ok = w.FPDFAnnot_GetColor(annot, colorType, rgbaPtr, rgbaPtr + 4, rgbaPtr + 8, rgbaPtr + 12);
    if (ok) {
      const rgba = new Uint32Array(Pdfium.memory.buffer, rgbaPtr, 4);
      const r = rgba[0] & 0xff;
      const g = rgba[1] & 0xff;
      const b = rgba[2] & 0xff;
      const a = rgba[3] & 0xff;
      return (((a << 24) | (r << 16) | (g << 8) | b) >>> 0);
    }
    // FPDFAnnot_GetColor fails whenever an /AP appearance stream exists.
    // Fall back to reading the appearance object's stroke/fill color and /CA
    // opacity without mutating /AP.
    const caKey = StringUtils.allocateUTF8('CA');
    const caPtr = w.malloc(4);
    let caAlpha = null;
    try {
      if (w.FPDFAnnot_GetNumberValue(annot, caKey, caPtr)) {
        const ca = Math.min(1, Math.max(0, new Float32Array(Pdfium.memory.buffer, caPtr, 1)[0]));
        caAlpha = Math.round(ca * 255);
      }
    } finally {
      StringUtils.freeUTF8(caKey);
      w.free(caPtr);
    }
    const isInterior = colorType === FPDFANNOT_COLORTYPE_INTERIORCOLOR;
    const preferFill = isInterior || subtype === FPDF_ANNOT_HIGHLIGHT || subtype === FPDF_ANNOT_TEXT;
    const objCount = w.FPDFAnnot_GetObjectCount(annot);
    for (let i = 0; i < objCount; i++) {
      const obj = w.FPDFAnnot_GetObject(annot, i);
      if (!obj) continue;
      const got = preferFill
        ? w.FPDFPageObj_GetFillColor(obj, rgbaPtr, rgbaPtr + 4, rgbaPtr + 8, rgbaPtr + 12)
        : w.FPDFPageObj_GetStrokeColor(obj, rgbaPtr, rgbaPtr + 4, rgbaPtr + 8, rgbaPtr + 12) ||
          w.FPDFPageObj_GetFillColor(obj, rgbaPtr, rgbaPtr + 4, rgbaPtr + 8, rgbaPtr + 12);
      if (got) {
        const rgba = new Uint32Array(Pdfium.memory.buffer, rgbaPtr, 4);
        const r = rgba[0] & 0xff;
        const g = rgba[1] & 0xff;
        const b = rgba[2] & 0xff;
        const alpha = caAlpha != null ? caAlpha : (rgba[3] & 0xff);
        return (((alpha << 24) | (r << 16) | (g << 8) | b) >>> 0);
      }
    }
    return null;
  } finally {
    w.free(rgbaPtr);
  }
}

function _writeAnnotColor(annot, colorType, color) {
  const a = (color >>> 24) & 0xff;
  const r = (color >>> 16) & 0xff;
  const g = (color >>> 8) & 0xff;
  const b = color & 0xff;
  Pdfium.wasmExports.FPDFAnnot_SetColor(annot, colorType, r, g, b, a);
}

function _writeAnnotStringField(annot, key, value, clearIfNull) {
  const keyPtr = StringUtils.allocateUTF8(key);
  try {
    if (value != null) {
      const valuePtr = StringUtils.allocateUTF16(value);
      try {
        Pdfium.wasmExports.FPDFAnnot_SetStringValue(annot, keyPtr, valuePtr);
      } finally {
        StringUtils.freeUTF16(valuePtr);
      }
    } else if (clearIfNull && Pdfium.wasmExports.FPDFAnnot_HasKey(annot, keyPtr)) {
      const emptyPtr = StringUtils.allocateUTF16('');
      try {
        Pdfium.wasmExports.FPDFAnnot_SetStringValue(annot, keyPtr, emptyPtr);
      } finally {
        StringUtils.freeUTF16(emptyPtr);
      }
    }
  } finally {
    StringUtils.freeUTF8(keyPtr);
  }
}

function _getAnnotStringFieldRaw(fieldName, annot) {
  const key = StringUtils.allocateUTF8(fieldName);
  try {
    const length = Pdfium.wasmExports.FPDFAnnot_GetStringValue(annot, key, null, 0);
    if (length <= 0) return null;

    const buffer = Pdfium.wasmExports.malloc(length);
    try {
      Pdfium.wasmExports.FPDFAnnot_GetStringValue(annot, key, buffer, length);
      const value = StringUtils.utf16BytesToString(new Uint8Array(Pdfium.memory.buffer, buffer, length));
      return value.length > 0 ? value : null;
    } finally {
      Pdfium.wasmExports.free(buffer);
    }
  } finally {
    StringUtils.freeUTF8(key);
  }
}

function _readEditableAnnotation(docHandle, pageHandle, annot, index) {
  const subtype = Pdfium.wasmExports.FPDFAnnot_GetSubtype(annot);
  const rectPtr = Pdfium.wasmExports.malloc(16);
  let rect = null;
  try {
    if (Pdfium.wasmExports.FPDFAnnot_GetRect(annot, rectPtr)) {
      const [l, t, r, b] = new Float32Array(Pdfium.memory.buffer, rectPtr, 4);
      rect = [l, Math.max(t, b), r, Math.min(t, b)];
    }
  } finally {
    Pdfium.wasmExports.free(rectPtr);
  }

  const name = _getAnnotStringFieldRaw('NM', annot);
  const color = _readAnnotColor(annot, FPDFANNOT_COLORTYPE_COLOR, subtype);
  const flags = Pdfium.wasmExports.FPDFAnnot_GetFlags(annot);
  const title = _getAnnotStringFieldRaw('T', annot);
  const content = _getAnnotStringFieldRaw('Contents', annot);
  const subject = _getAnnotStringFieldRaw('Subj', annot);
  const modificationDate = _getAnnotStringFieldRaw('M', annot);
  const creationDate = _getAnnotStringFieldRaw('CreationDate', annot);

  const result = {
    index,
    name,
    subtype,
    rect,
    color,
    flags,
    title,
    content,
    subject,
    modificationDate,
    creationDate,
  };

  if (
    subtype === FPDF_ANNOT_HIGHLIGHT ||
    subtype === FPDF_ANNOT_UNDERLINE ||
    subtype === FPDF_ANNOT_SQUIGGLY ||
    subtype === FPDF_ANNOT_STRIKEOUT
  ) {
    const rects = [];
    if (Pdfium.wasmExports.FPDFAnnot_HasAttachmentPoints(annot)) {
      const qCount = Pdfium.wasmExports.FPDFAnnot_CountAttachmentPoints(annot);
      const quadPtr = Pdfium.wasmExports.malloc(32);
      try {
        for (let q = 0; q < qCount; q++) {
          if (Pdfium.wasmExports.FPDFAnnot_GetAttachmentPoints(annot, q, quadPtr)) {
            const qv = new Float32Array(Pdfium.memory.buffer, quadPtr, 8);
            const minX = Math.min(qv[0], qv[2], qv[4], qv[6]);
            const maxX = Math.max(qv[0], qv[2], qv[4], qv[6]);
            const minY = Math.min(qv[1], qv[3], qv[5], qv[7]);
            const maxY = Math.max(qv[1], qv[3], qv[5], qv[7]);
            rects.push([minX, maxY, maxX, minY]);
          }
        }
      } finally {
        Pdfium.wasmExports.free(quadPtr);
      }
    }
    result.rects = rects;
  } else if (subtype === FPDF_ANNOT_TEXT) {
    result.iconName = _getAnnotStringFieldRaw('Name', annot);
  } else if (subtype === FPDF_ANNOT_FREETEXT) {
    const storedFlags = _getAnnotStringFieldRaw(FREETEXT_FLAGS_KEY, annot);
    if (storedFlags != null) {
      const parsedFlags = Number.parseInt(storedFlags, 10);
      if (Number.isFinite(parsedFlags)) result.flags = parsedFlags;
    }
    const da = _parseDefaultAppearance(_getAnnotStringFieldRaw('DA', annot));
    const storedColor = _hexToArgb(_getAnnotStringFieldRaw(FREETEXT_COLOR_KEY, annot));
    if (storedColor != null) result.color = storedColor;
    result.interiorColor =
      _hexToArgb(_getAnnotStringFieldRaw(FREETEXT_INTERIOR_COLOR_KEY, annot)) ??
      _readAnnotColor(annot, FPDFANNOT_COLORTYPE_INTERIORCOLOR, subtype);
    result.textColor = _hexToArgb(_getAnnotStringFieldRaw(FREETEXT_TEXT_COLOR_KEY, annot)) ?? da.textColor;
    const storedFontSize = Number.parseFloat(_getAnnotStringFieldRaw(FREETEXT_FONT_SIZE_KEY, annot) ?? '');
    result.fontSize = Number.isFinite(storedFontSize) && storedFontSize > 0 ? storedFontSize : (da.fontSize ?? 12.0);
    result.fontFace = _getAnnotStringFieldRaw(FREETEXT_FONT_FACE_KEY, annot) ?? da.fontFace;
    const storedAlign = _getAnnotStringFieldRaw(FREETEXT_ALIGN_KEY, annot);
    if (storedAlign) {
      result.textAlign = storedAlign;
    } else {
      const qKey = StringUtils.allocateUTF8('Q');
      const qVal = Pdfium.wasmExports.malloc(4);
      try {
        const hasQ = Pdfium.wasmExports.FPDFAnnot_GetNumberValue(annot, qKey, qVal);
        const q = hasQ ? Math.round(new Float32Array(Pdfium.memory.buffer, qVal, 1)[0]) : 0;
        result.textAlign = q === 1 ? 'center' : q === 2 ? 'right' : 'left';
      } finally {
        StringUtils.freeUTF8(qKey);
        Pdfium.wasmExports.free(qVal);
      }
    }
    result.textVerticalAlign = _getAnnotStringFieldRaw(FREETEXT_VERTICAL_ALIGN_KEY, annot) ?? 'top';
    result.borderWidth = _readAnnotBorderWidth(pageHandle, annot, 0.0);
    const rawRuns = _getAnnotStringFieldRaw(FREETEXT_RUNS_KEY, annot);
    if (rawRuns) {
      try {
        const parsed = JSON.parse(rawRuns);
        if (Array.isArray(parsed)) {
          const needsImages = parsed.some(
            (line) => Array.isArray(line) && line.some((item) => item && item.i && typeof item.i === 'object'),
          );
          let companion = 0;
          const imageObjects = [];
          if (needsImages) {
            const nm = _getAnnotStringFieldRaw('NM', annot);
            if (nm) {
              const compIdx = _findCompanionStampIndex(pageHandle, nm);
              if (compIdx >= 0) {
                companion = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, compIdx);
                if (companion) {
                  const objCount = Pdfium.wasmExports.FPDFAnnot_GetObjectCount(companion);
                  for (let k = 0; k < objCount; k++) {
                    const obj = Pdfium.wasmExports.FPDFAnnot_GetObject(companion, k);
                    if (obj && Pdfium.wasmExports.FPDFPageObj_GetType(obj) === FPDF_PAGEOBJ_IMAGE) {
                      imageObjects.push(obj);
                    }
                  }
                }
              }
            }
          }
          try {
            result.appearanceRuns = parsed.map((line) =>
              Array.isArray(line)
                ? line.map((item) => {
                    let image = null;
                    if (item.i && typeof item.i === 'object') {
                      const idx = item.i.idx;
                      const scale = item.i.s;
                      const advance = item.i.a ?? null;
                      if (
                        Number.isInteger(idx) &&
                        typeof scale === 'number' &&
                        scale > 0 &&
                        idx >= 0 &&
                        idx < imageObjects.length
                      ) {
                        image = _extractImageObjRgba(docHandle, pageHandle, imageObjects[idx], scale, advance);
                      }
                    }
                    return {
                      text: item.t ?? '',
                      fontFace: item.f ?? null,
                      x: Number(item.x) || 0,
                      ...(image ? { image } : {}),
                    };
                  })
                : [],
            );
          } finally {
            if (companion) Pdfium.wasmExports.FPDFPage_CloseAnnot(companion);
          }
        }
      } catch (_) {}
    }
  } else if (subtype === FPDF_ANNOT_SQUARE || subtype === FPDF_ANNOT_CIRCLE) {
    result.borderWidth = _readAnnotBorderWidth(pageHandle, annot, 1.0);
    result.interiorColor = _readAnnotColor(annot, FPDFANNOT_COLORTYPE_INTERIORCOLOR, subtype);
  } else if (subtype === FPDF_ANNOT_INK) {
    result.borderWidth = _readAnnotBorderWidth(pageHandle, annot, 1.0);
    const strokeCount = Pdfium.wasmExports.FPDFAnnot_GetInkListCount(annot);
    const strokes = [];
    for (let s = 0; s < strokeCount; s++) {
      const ptCount = Pdfium.wasmExports.FPDFAnnot_GetInkListPath(annot, s, 0, 0);
      if (ptCount <= 0) continue;
      const ptsPtr = Pdfium.wasmExports.malloc(ptCount * 8);
      try {
        const written = Pdfium.wasmExports.FPDFAnnot_GetInkListPath(annot, s, ptsPtr, ptCount);
        const ptsView = new Float32Array(Pdfium.memory.buffer, ptsPtr, written * 2);
        const points = [];
        for (let k = 0; k < written; k++) {
          points.push([ptsView[k * 2], ptsView[k * 2 + 1]]);
        }
        strokes.push(points);
      } finally {
        Pdfium.wasmExports.free(ptsPtr);
      }
    }
    result.strokes = strokes;
  }

  return result;
}

function _applyEditableAnnotationProperties(annot, data, isUpdate) {
  if (isUpdate) {
    Pdfium.wasmExports.FPDFAnnot_SetAP(annot, FPDF_ANNOT_APPEARANCEMODE_NORMAL, 0);
  }

  const [rl, rt, rr, rb] = data.rect;
  const rectPtr = Pdfium.wasmExports.malloc(16);
  try {
    const view = new Float32Array(Pdfium.memory.buffer, rectPtr, 4);
    view[0] = Math.min(rl, rr);
    view[1] = Math.max(rt, rb);
    view[2] = Math.max(rl, rr);
    view[3] = Math.min(rt, rb);
    Pdfium.wasmExports.FPDFAnnot_SetRect(annot, rectPtr);
  } finally {
    Pdfium.wasmExports.free(rectPtr);
  }

  Pdfium.wasmExports.FPDFAnnot_SetFlags(annot, data.flags ?? 0);

  if (data.color != null) {
    _writeAnnotColor(annot, FPDFANNOT_COLORTYPE_COLOR, data.color);
  }

  if (typeof data.name === 'string' && data.name.length > 0) {
    _writeAnnotStringField(annot, 'NM', data.name, false);
  }
  _writeAnnotStringField(annot, 'T', data.title ?? null, isUpdate);
  _writeAnnotStringField(annot, 'Contents', data.content ?? null, isUpdate);
  _writeAnnotStringField(annot, 'Subj', data.subject ?? null, isUpdate);
  _writeAnnotStringField(annot, 'M', data.modificationDate ?? null, isUpdate);
  _writeAnnotStringField(annot, 'CreationDate', data.creationDate ?? null, isUpdate);

  const subtype = data.subtype;
  if (
    subtype === FPDF_ANNOT_HIGHLIGHT ||
    subtype === FPDF_ANNOT_UNDERLINE ||
    subtype === FPDF_ANNOT_SQUIGGLY ||
    subtype === FPDF_ANNOT_STRIKEOUT
  ) {
    const existingCount =
      isUpdate && Pdfium.wasmExports.FPDFAnnot_HasAttachmentPoints(annot)
        ? Pdfium.wasmExports.FPDFAnnot_CountAttachmentPoints(annot)
        : 0;
    const quadPtr = Pdfium.wasmExports.malloc(32);
    try {
      for (let i = 0; i < data.rects.length; i++) {
        const [ql, qt, qr, qb] = data.rects[i];
        const l = Math.min(ql, qr);
        const r = Math.max(ql, qr);
        const t = Math.max(qt, qb);
        const b = Math.min(qt, qb);
        const qv = new Float32Array(Pdfium.memory.buffer, quadPtr, 8);
        qv[0] = l;
        qv[1] = t;
        qv[2] = r;
        qv[3] = t;
        qv[4] = l;
        qv[5] = b;
        qv[6] = r;
        qv[7] = b;
        if (i < existingCount) {
          Pdfium.wasmExports.FPDFAnnot_SetAttachmentPoints(annot, i, quadPtr);
        } else {
          Pdfium.wasmExports.FPDFAnnot_AppendAttachmentPoints(annot, quadPtr);
        }
      }
    } finally {
      Pdfium.wasmExports.free(quadPtr);
    }
  } else if (subtype === FPDF_ANNOT_TEXT) {
    // PDFium's C API cannot write PDF Name objects (/Name), so existing /Name
    // entries are preserved untouched when unchanged on update.
  } else if (subtype === FPDF_ANNOT_FREETEXT) {
    Pdfium.wasmExports.FPDFAnnot_SetFlags(
      annot,
      ((data.flags ?? 4) | FPDF_ANNOT_FLAG_NOVIEW) & ~FPDF_ANNOT_FLAG_PRINT,
    );
    Pdfium.wasmExports.FPDFAnnot_SetBorder(annot, 0.0, 0.0, data.borderWidth ?? 0.0);
    if (data.interiorColor != null) {
      _writeAnnotColor(annot, FPDFANNOT_COLORTYPE_INTERIORCOLOR, data.interiorColor);
    }
    _writeAnnotStringField(annot, 'DA', _formatDefaultAppearance(data), false);
    _writeAnnotStringField(annot, FREETEXT_FLAGS_KEY, String(data.flags ?? 4), false);
    _writeAnnotStringField(annot, FREETEXT_COLOR_KEY, data.color != null ? _argbToHex(data.color) : null, isUpdate);
    _writeAnnotStringField(
      annot,
      FREETEXT_INTERIOR_COLOR_KEY,
      data.interiorColor != null ? _argbToHex(data.interiorColor) : null,
      isUpdate,
    );
    _writeAnnotStringField(
      annot,
      FREETEXT_TEXT_COLOR_KEY,
      data.textColor != null ? _argbToHex(data.textColor) : null,
      isUpdate,
    );
    _writeAnnotStringField(annot, FREETEXT_FONT_SIZE_KEY, String(data.fontSize ?? 12.0), false);
    _writeAnnotStringField(annot, FREETEXT_FONT_FACE_KEY, data.fontFace ?? null, isUpdate);
    _writeAnnotStringField(annot, FREETEXT_ALIGN_KEY, data.textAlign ?? 'left', false);
    _writeAnnotStringField(annot, FREETEXT_VERTICAL_ALIGN_KEY, data.textVerticalAlign ?? 'top', false);
    let imgIdx = 0;
    const persistedRuns = Array.isArray(data.appearanceRuns)
      ? JSON.stringify(
          data.appearanceRuns.map((line) =>
            line.map((run) => ({
              t: run.text ?? '',
              ...(run.fontFace != null ? { f: run.fontFace } : {}),
              x: run.x ?? 0,
              ...(run.image
                ? {
                    i: {
                      idx: imgIdx++,
                      s: run.image.scale,
                      ...(run.image.advance != null ? { a: run.image.advance } : {}),
                    },
                  }
                : {}),
            })),
          ),
        )
      : null;
    _writeAnnotStringField(annot, FREETEXT_RUNS_KEY, persistedRuns, isUpdate);
  } else if (subtype === FPDF_ANNOT_SQUARE || subtype === FPDF_ANNOT_CIRCLE) {
    Pdfium.wasmExports.FPDFAnnot_SetBorder(annot, 0.0, 0.0, data.borderWidth ?? 1.0);
    if (data.interiorColor != null) {
      _writeAnnotColor(annot, FPDFANNOT_COLORTYPE_INTERIORCOLOR, data.interiorColor);
    }
  } else if (subtype === FPDF_ANNOT_INK) {
    Pdfium.wasmExports.FPDFAnnot_SetBorder(annot, 0.0, 0.0, data.borderWidth ?? 2.0);
    if (isUpdate) {
      Pdfium.wasmExports.FPDFAnnot_RemoveInkList(annot);
    }
    for (const stroke of data.strokes) {
      const ptsPtr = Pdfium.wasmExports.malloc(stroke.length * 8);
      try {
        const view = new Float32Array(Pdfium.memory.buffer, ptsPtr, stroke.length * 2);
        for (let i = 0; i < stroke.length; i++) {
          view[i * 2] = stroke[i][0];
          view[i * 2 + 1] = stroke[i][1];
        }
        Pdfium.wasmExports.FPDFAnnot_AddInkStroke(annot, ptsPtr, stroke.length);
      } finally {
        Pdfium.wasmExports.free(ptsPtr);
      }
    }
  }
}

function loadAnnotations(params) {
  return _withDocumentOperation(params, async (lifetime) => {
    await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
    lifetime.assertOpen();
    const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(params.docHandle, params.pageIndex);
    if (!pageHandle) {
      throw new Error('Failed to load page.');
    }
    try {
      const count = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle);
      const annotations = [];
      for (let i = 0; i < count; i++) {
        const annot = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, i);
        if (!annot) continue;
        try {
          if (_getAnnotStringFieldRaw(FREETEXT_APPEARANCE_KEY, annot) != null) continue;
          annotations.push(_readEditableAnnotation(params.docHandle, pageHandle, annot, i));
        } finally {
          Pdfium.wasmExports.FPDFPage_CloseAnnot(annot);
        }
      }
      return { annotations };
    } finally {
      Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    }
  });
}

function addAnnotation(params) {
  return _withDocumentOperation(params, async (lifetime) => {
    await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
    lifetime.assertOpen();
    const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(params.docHandle, params.pageIndex);
    if (!pageHandle) {
      throw new Error('Failed to load page.');
    }
    let annot = 0;
    let stamp = 0;
    const pendingBitmaps = [];
    try {
      if (params.annotation.subtype === FPDF_ANNOT_TEXT && params.annotation.iconName != null) {
        throw new Error(
          'PDFium does not provide an API to write sticky-note iconName as a PDF name object; omit iconName or use the CoreGraphics backend.',
        );
      }
      annot = Pdfium.wasmExports.FPDFPage_CreateAnnot(pageHandle, params.annotation.subtype);
      if (!annot) {
        throw new Error('Failed to create annotation.');
      }
      _applyEditableAnnotationProperties(annot, params.annotation, false);
      const index = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle) - 1;
      if (params.annotation.subtype === FPDF_ANNOT_FREETEXT) {
        let nm = typeof params.annotation.name === 'string' && params.annotation.name.length > 0 ? params.annotation.name : null;
        if (!nm) {
          nm = _generateUniqueFreeTextNm(pageHandle);
          _writeAnnotStringField(annot, 'NM', nm, false);
        }
        stamp = Pdfium.wasmExports.FPDFPage_CreateAnnot(pageHandle, FPDF_ANNOT_STAMP);
        if (stamp) {
          _populateFreeTextCompanionStamp(params.docHandle, pageHandle, stamp, params.annotation, nm, pendingBitmaps);
        }
        _forceAnnotAppearances(pageHandle);
        Pdfium.wasmExports.FPDFPage_GenerateContent(pageHandle);
      }
      return { annotation: _readEditableAnnotation(params.docHandle, pageHandle, annot, index) };
    } finally {
      for (const item of pendingBitmaps) {
        Pdfium.wasmExports.FPDFBitmap_Destroy(item.bmp);
        Pdfium.wasmExports.free(item.buf);
      }
      if (stamp) Pdfium.wasmExports.FPDFPage_CloseAnnot(stamp);
      if (annot) Pdfium.wasmExports.FPDFPage_CloseAnnot(annot);
      Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    }
  });
}

function updateAnnotation(params) {
  return _withDocumentOperation(params, async (lifetime) => {
    await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
    lifetime.assertOpen();
    const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(params.docHandle, params.pageIndex);
    if (!pageHandle) {
      return { annotation: null, errorKind: 'loadFailed', message: 'Failed to load page.', count: 0 };
    }
    let annot = 0;
    let stamp = 0;
    const pendingBitmaps = [];
    try {
      const count = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle);
      if (params.index < 0 || params.index >= count) {
        return { annotation: null, errorKind: 'outOfRange', message: null, count };
      }
      annot = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, params.index);
      if (!annot) {
        return {
          annotation: null,
          errorKind: 'loadFailed',
          message: `Failed to load annotation at index ${params.index}.`,
          count,
        };
      }
      const existingSubtype = Pdfium.wasmExports.FPDFAnnot_GetSubtype(annot);
      if (existingSubtype !== params.annotation.subtype) {
        return {
          annotation: null,
          errorKind: 'subtypeMismatch',
          message: `Cannot update annotation at index ${params.index} of subtype ${existingSubtype} with subtype ${params.annotation.subtype}.`,
          count,
        };
      }
      const subtype = params.annotation.subtype;
      if (
        subtype === FPDF_ANNOT_HIGHLIGHT ||
        subtype === FPDF_ANNOT_UNDERLINE ||
        subtype === FPDF_ANNOT_SQUIGGLY ||
        subtype === FPDF_ANNOT_STRIKEOUT
      ) {
        const existingQuads = Pdfium.wasmExports.FPDFAnnot_HasAttachmentPoints(annot)
          ? Pdfium.wasmExports.FPDFAnnot_CountAttachmentPoints(annot)
          : 0;
        if (params.annotation.rects.length < existingQuads) {
          return {
            annotation: null,
            errorKind: 'quadShrink',
            message: `Updating a text markup annotation with fewer rects (${existingQuads} -> ${params.annotation.rects.length}) is not supported in place; remove and re-add the annotation instead.`,
            count,
          };
        }
      }
      if (subtype === FPDF_ANNOT_TEXT) {
        const existingIconName = _getAnnotStringFieldRaw('Name', annot);
        if ((params.annotation.iconName ?? null) !== (existingIconName ?? null)) {
          return {
            annotation: null,
            errorKind: 'unsupported',
            message:
              'PDFium does not provide an API to modify sticky-note iconName as a PDF name object; keep iconName unchanged or use the CoreGraphics backend.',
            count,
          };
        }
      }
      const existingNm = _getAnnotStringFieldRaw('NM', annot);
      const needsRecreate =
        ((subtype === FPDF_ANNOT_SQUARE || subtype === FPDF_ANNOT_CIRCLE) &&
          params.annotation.interiorColor == null &&
          _hasAnnotKeyOfType(annot, 'IC', FPDF_OBJECT_ARRAY)) ||
        ((subtype === FPDF_ANNOT_SQUARE || subtype === FPDF_ANNOT_CIRCLE || subtype === FPDF_ANNOT_INK) &&
          _hasAnnotKeyOfType(annot, 'BS', FPDF_OBJECT_DICTIONARY));
      let resultIndex = params.index;
      if (needsRecreate) {
        Pdfium.wasmExports.FPDFPage_CloseAnnot(annot);
        annot = 0;
        if (!Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, params.index)) {
          return {
            annotation: null,
            errorKind: 'loadFailed',
            message: `Failed to replace annotation at index ${params.index}.`,
            count,
          };
        }
        annot = Pdfium.wasmExports.FPDFPage_CreateAnnot(pageHandle, subtype);
        if (!annot) {
          return {
            annotation: null,
            errorKind: 'loadFailed',
            message: `Failed to recreate annotation at index ${params.index}.`,
            count,
          };
        }
        if (existingNm && !(typeof params.annotation.name === 'string' && params.annotation.name.length > 0)) {
          _writeAnnotStringField(annot, 'NM', existingNm, false);
        }
        _applyEditableAnnotationProperties(annot, params.annotation, false);
        resultIndex = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle) - 1;
      } else {
        _applyEditableAnnotationProperties(annot, params.annotation, true);
      }
      if (subtype === FPDF_ANNOT_FREETEXT) {
        let nm = _getAnnotStringFieldRaw('NM', annot);
        if (!nm) {
          nm = _generateUniqueFreeTextNm(pageHandle);
          _writeAnnotStringField(annot, 'NM', nm, false);
        }
        const lookupNm = existingNm || nm;
        const existingStampIndex = _findCompanionStampIndex(pageHandle, lookupNm);
        stamp =
          existingStampIndex >= 0
            ? Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, existingStampIndex)
            : Pdfium.wasmExports.FPDFPage_CreateAnnot(pageHandle, FPDF_ANNOT_STAMP);
        if (stamp) {
          _populateFreeTextCompanionStamp(params.docHandle, pageHandle, stamp, params.annotation, nm, pendingBitmaps);
        }
        _forceAnnotAppearances(pageHandle);
        Pdfium.wasmExports.FPDFPage_GenerateContent(pageHandle);
      }
      return {
        annotation: _readEditableAnnotation(params.docHandle, pageHandle, annot, resultIndex),
        errorKind: 'none',
        message: null,
        count,
      };
    } finally {
      for (const item of pendingBitmaps) {
        Pdfium.wasmExports.FPDFBitmap_Destroy(item.bmp);
        Pdfium.wasmExports.free(item.buf);
      }
      if (stamp) Pdfium.wasmExports.FPDFPage_CloseAnnot(stamp);
      if (annot) Pdfium.wasmExports.FPDFPage_CloseAnnot(annot);
      Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    }
  });
}

function replaceAnnotation(params) {
  return _withDocumentOperation(params, async (lifetime) => {
    await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
    lifetime.assertOpen();
    const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(params.docHandle, params.pageIndex);
    if (!pageHandle) {
      return { annotation: null, errorKind: 'loadFailed', message: 'Failed to load page.', count: 0 };
    }
    let newAnnot = 0;
    let newStamp = 0;
    let reloaded = 0;
    const pendingBitmaps = [];
    try {
      const initialCount = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle);
      if (params.index < 0 || params.index >= initialCount) {
        return { annotation: null, errorKind: 'outOfRange', message: null, count: initialCount };
      }
      if (params.annotation.subtype === FPDF_ANNOT_TEXT && params.annotation.iconName != null) {
        return {
          annotation: null,
          errorKind: 'unsupported',
          message:
            'PDFium does not provide an API to write sticky-note iconName as a PDF name object; omit iconName or use the CoreGraphics backend.',
          count: initialCount,
        };
      }
      let oldCompanionIndex = -1;
      const oldAnnot = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, params.index);
      if (!oldAnnot) {
        return {
          annotation: null,
          errorKind: 'loadFailed',
          message: `Failed to load annotation at index ${params.index}.`,
          count: initialCount,
        };
      }
      try {
        if (Pdfium.wasmExports.FPDFAnnot_GetSubtype(oldAnnot) === FPDF_ANNOT_FREETEXT) {
          const oldNm = _getAnnotStringFieldRaw('NM', oldAnnot);
          if (oldNm) oldCompanionIndex = _findCompanionStampIndex(pageHandle, oldNm);
        }
      } finally {
        Pdfium.wasmExports.FPDFPage_CloseAnnot(oldAnnot);
      }

      newAnnot = Pdfium.wasmExports.FPDFPage_CreateAnnot(pageHandle, params.annotation.subtype);
      if (!newAnnot) {
        return {
          annotation: null,
          errorKind: 'loadFailed',
          message: 'Failed to create replacement annotation.',
          count: initialCount,
        };
      }
      _applyEditableAnnotationProperties(newAnnot, params.annotation, false);
      if (params.annotation.subtype === FPDF_ANNOT_FREETEXT) {
        let nm =
          typeof params.annotation.name === 'string' && params.annotation.name.length > 0
            ? params.annotation.name
            : null;
        if (!nm) {
          nm = _generateUniqueFreeTextNm(pageHandle);
          _writeAnnotStringField(newAnnot, 'NM', nm, false);
        }
        newStamp = Pdfium.wasmExports.FPDFPage_CreateAnnot(pageHandle, FPDF_ANNOT_STAMP);
        if (newStamp) {
          _populateFreeTextCompanionStamp(params.docHandle, pageHandle, newStamp, params.annotation, nm, pendingBitmaps);
        }
      }

      if (newStamp) {
        Pdfium.wasmExports.FPDFPage_CloseAnnot(newStamp);
        newStamp = 0;
      }
      Pdfium.wasmExports.FPDFPage_CloseAnnot(newAnnot);
      newAnnot = 0;

      let removedCount = 0;
      if (oldCompanionIndex >= 0 && oldCompanionIndex !== params.index) {
        if (oldCompanionIndex > params.index) {
          if (Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, oldCompanionIndex)) removedCount++;
          if (Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, params.index)) removedCount++;
        } else {
          if (Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, params.index)) removedCount++;
          if (Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, oldCompanionIndex)) removedCount++;
        }
      } else {
        if (Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, params.index)) removedCount++;
      }

      if (params.annotation.subtype === FPDF_ANNOT_FREETEXT || oldCompanionIndex >= 0) {
        _forceAnnotAppearances(pageHandle);
        Pdfium.wasmExports.FPDFPage_GenerateContent(pageHandle);
      }

      const resultIndex = initialCount - removedCount;
      reloaded = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, resultIndex);
      if (!reloaded) {
        return {
          annotation: null,
          errorKind: 'loadFailed',
          message: `Failed to reload replacement annotation at index ${resultIndex}.`,
          count: initialCount,
        };
      }
      return {
        annotation: _readEditableAnnotation(params.docHandle, pageHandle, reloaded, resultIndex),
        errorKind: 'none',
        message: null,
        count: initialCount,
      };
    } finally {
      for (const item of pendingBitmaps) {
        Pdfium.wasmExports.FPDFBitmap_Destroy(item.bmp);
        Pdfium.wasmExports.free(item.buf);
      }
      if (reloaded) Pdfium.wasmExports.FPDFPage_CloseAnnot(reloaded);
      if (newStamp) Pdfium.wasmExports.FPDFPage_CloseAnnot(newStamp);
      if (newAnnot) Pdfium.wasmExports.FPDFPage_CloseAnnot(newAnnot);
      Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    }
  });
}

function removeAnnotation(params) {
  return _withDocumentOperation(params, async (lifetime) => {
    await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
    lifetime.assertOpen();
    const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(params.docHandle, params.pageIndex);
    if (!pageHandle) {
      throw new Error('Failed to load page.');
    }
    try {
      const count = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle);
      if (params.index < 0 || params.index >= count) {
        return { removed: false };
      }
      let companionIndex = -1;
      const annot = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, params.index);
      if (annot) {
        try {
          if (Pdfium.wasmExports.FPDFAnnot_GetSubtype(annot) === FPDF_ANNOT_FREETEXT) {
            const nm = _getAnnotStringFieldRaw('NM', annot);
            if (nm) companionIndex = _findCompanionStampIndex(pageHandle, nm);
          }
        } finally {
          Pdfium.wasmExports.FPDFPage_CloseAnnot(annot);
        }
      }
      if (companionIndex >= 0 && companionIndex !== params.index) {
        let ok;
        if (companionIndex > params.index) {
          Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, companionIndex);
          ok = Boolean(Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, params.index));
        } else {
          ok = Boolean(Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, params.index));
          Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, companionIndex);
        }
        Pdfium.wasmExports.FPDFPage_GenerateContent(pageHandle);
        return { removed: ok };
      }
      return { removed: Boolean(Pdfium.wasmExports.FPDFPage_RemoveAnnot(pageHandle, params.index)) };
    } finally {
      Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    }
  });
}

const FPDF_ANNOT_WIDGET = 20;

const FPDF_FORMFIELD_UNKNOWN = 0;
const FPDF_FORMFIELD_PUSHBUTTON = 1;
const FPDF_FORMFIELD_CHECKBOX = 2;
const FPDF_FORMFIELD_RADIOBUTTON = 3;
const FPDF_FORMFIELD_COMBOBOX = 4;
const FPDF_FORMFIELD_LISTBOX = 5;
const FPDF_FORMFIELD_TEXTFIELD = 6;
const FPDF_FORMFIELD_SIGNATURE = 7;

const FPDF_FORMFLAG_READONLY = 1;
const FPDF_FORMFLAG_CHOICE_EDIT = 262144;
const FPDF_FORMFLAG_CHOICE_MULTI_SELECT = 2097152;

function _readFormUtf16(getter) {
  const byteLen = getter(0, 0);
  if (byteLen <= 2) return null;
  const buf = Pdfium.wasmExports.malloc(byteLen);
  if (!buf) return null;
  try {
    const written = getter(buf, byteLen);
    if (written <= 2) return null;
    const units = new Uint16Array(Pdfium.memory.buffer, buf, written >> 1);
    let end = units.length;
    while (end > 0 && units[end - 1] === 0) end--;
    let out = '';
    for (let i = 0; i < end; i++) out += String.fromCharCode(units[i]);
    return out;
  } finally {
    Pdfium.wasmExports.free(buf);
  }
}

function _readFormField(formHandle, annot, annotationIndex) {
  const w = Pdfium.wasmExports;
  if (w.FPDFAnnot_GetSubtype(annot) !== FPDF_ANNOT_WIDGET) return null;
  const type = w.FPDFAnnot_GetFormFieldType(formHandle, annot);
  const name = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormFieldName(formHandle, annot, b, l)) ?? '';
  const alternateName = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormFieldAlternateName(formHandle, annot, b, l));
  const flags = w.FPDFAnnot_GetFormFieldFlags(formHandle, annot);
  const annotationFlags = typeof w.FPDFAnnot_GetFlags === 'function' ? w.FPDFAnnot_GetFlags(annot) : 0;
  const controlCountRaw = w.FPDFAnnot_GetFormControlCount(formHandle, annot);
  const controlIndexRaw = w.FPDFAnnot_GetFormControlIndex(formHandle, annot);
  const controlCount = controlCountRaw > 0 ? controlCountRaw : 1;
  const controlIndex = controlIndexRaw >= 0 ? controlIndexRaw : 0;

  let rect = [0, 0, 0, 0];
  const rectPtr = w.malloc(16);
  try {
    if (w.FPDFAnnot_GetRect(annot, rectPtr)) {
      const f = new Float32Array(Pdfium.memory.buffer, rectPtr, 4);
      rect = [f[0], f[1], f[2], f[3]];
    }
  } finally {
    w.free(rectPtr);
  }

  const base = {
    annotationIndex,
    type,
    name,
    alternateName,
    rect,
    flags,
    annotationFlags,
    controlIndex,
    controlCount,
  };

  if (typeof w.FPDFAnnot_GetFormAdditionalActionJavaScript === 'function') {
    const keystrokeScript = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormAdditionalActionJavaScript(formHandle, annot, 12, b, l));
    const formatScript = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormAdditionalActionJavaScript(formHandle, annot, 13, b, l));
    const validateScript = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormAdditionalActionJavaScript(formHandle, annot, 14, b, l));
    const calculateScript = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormAdditionalActionJavaScript(formHandle, annot, 15, b, l));
    if (keystrokeScript || formatScript || validateScript || calculateScript) {
      base.actions = {
        keystrokeScript,
        formatScript,
        validateScript,
        calculateScript,
      };
    }
  }

  if (type === FPDF_FORMFIELD_TEXTFIELD) {
    base.value = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormFieldValue(formHandle, annot, b, l)) ?? '';
  } else if (type === FPDF_FORMFIELD_CHECKBOX || type === FPDF_FORMFIELD_RADIOBUTTON) {
    base.isChecked = Boolean(w.FPDFAnnot_IsChecked(formHandle, annot));
    base.exportValue = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormFieldExportValue(formHandle, annot, b, l));
  } else if (type === FPDF_FORMFIELD_COMBOBOX || type === FPDF_FORMFIELD_LISTBOX) {
    const optCount = w.FPDFAnnot_GetOptionCount(formHandle, annot);
    const options = [];
    const selectedIndices = [];
    for (let i = 0; i < optCount; i++) {
      const label = _readFormUtf16((b, l) => w.FPDFAnnot_GetOptionLabel(formHandle, annot, i, b, l)) ?? '';
      const isSelected = Boolean(w.FPDFAnnot_IsOptionSelected(formHandle, annot, i));
      options.push({ index: i, label, isSelected });
      if (isSelected) selectedIndices.push(i);
    }
    base.options = options;
    base.selectedIndices = selectedIndices;
    if (type === FPDF_FORMFIELD_COMBOBOX) {
      base.value = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormFieldValue(formHandle, annot, b, l));
    }
  }
  return base;
}

function loadFormFields(params) {
  return _withDocumentOperation(params, async (lifetime) => {
    const formHandle = lifetime.formHandle;
    if (!formHandle) return { fields: [] };
    await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
    lifetime.assertOpen();
    const pageHandle = Pdfium.wasmExports.FPDF_LoadPage(params.docHandle, params.pageIndex);
    if (!pageHandle) {
      throw new Error('Failed to load page.');
    }
    Pdfium.wasmExports.FORM_OnAfterLoadPage(pageHandle, formHandle);
    try {
      const count = Pdfium.wasmExports.FPDFPage_GetAnnotCount(pageHandle);
      const fields = [];
      for (let i = 0; i < count; i++) {
        const annot = Pdfium.wasmExports.FPDFPage_GetAnnot(pageHandle, i);
        if (!annot) continue;
        try {
          const field = _readFormField(formHandle, annot, i);
          if (field) fields.push(field);
        } finally {
          Pdfium.wasmExports.FPDFPage_CloseAnnot(annot);
        }
      }
      return { fields };
    } finally {
      Pdfium.wasmExports.FORM_OnBeforeClosePage(pageHandle, formHandle);
      Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    }
  });
}

function _toggleWasmButtonWidget(formHandle, pageHandle, annot, wantChecked) {
  const w = Pdfium.wasmExports;
  w.FORM_SetFocusedAnnot(formHandle, annot);
  w.FORM_OnChar(formHandle, pageHandle, 0x20, 0);
  if (Boolean(w.FPDFAnnot_IsChecked(formHandle, annot)) !== wantChecked) {
    const rectPtr = w.malloc(16);
    try {
      if (w.FPDFAnnot_GetRect(annot, rectPtr)) {
        const f = new Float32Array(Pdfium.memory.buffer, rectPtr, 4);
        const cx = (f[0] + f[2]) / 2.0;
        const cy = (f[1] + f[3]) / 2.0;
        w.FORM_OnLButtonDown(formHandle, pageHandle, 0, cx, cy);
        w.FORM_OnLButtonUp(formHandle, pageHandle, 0, cx, cy);
      }
    } finally {
      w.free(rectPtr);
    }
  }
}

function updateFormField(params) {
  return _withDocumentOperation(params, async (lifetime) => {
    const formHandle = lifetime.formHandle;
    if (!formHandle) {
      return { field: null, errorKind: 'unsupported', message: 'Form fill environment is not available.', count: 0 };
    }
    await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
    lifetime.assertOpen();
    const w = Pdfium.wasmExports;
    const pageHandle = w.FPDF_LoadPage(params.docHandle, params.pageIndex);
    if (!pageHandle) {
      return { field: null, errorKind: 'failed', message: 'Failed to load page.', count: 0 };
    }
    w.FORM_OnAfterLoadPage(pageHandle, formHandle);
    let annot = 0;
    try {
      const f = params.field;
      const count = w.FPDFPage_GetAnnotCount(pageHandle);
      if (f.annotationIndex < 0 || f.annotationIndex >= count) {
        return { field: null, errorKind: 'outOfRange', message: null, count };
      }
      annot = w.FPDFPage_GetAnnot(pageHandle, f.annotationIndex);
      if (!annot) {
        return { field: null, errorKind: 'failed', message: `Failed to load annotation at index ${f.annotationIndex}.`, count };
      }
      if (w.FPDFAnnot_GetSubtype(annot) !== FPDF_ANNOT_WIDGET) {
        return { field: null, errorKind: 'notWidget', message: `Annotation at index ${f.annotationIndex} is not a form widget.`, count };
      }
      const actualType = w.FPDFAnnot_GetFormFieldType(formHandle, annot);
      if (actualType !== f.type) {
        return {
          field: null,
          errorKind: 'typeMismatch',
          message: `Form field type mismatch at index ${f.annotationIndex}: expected ${actualType}, got ${f.type}.`,
          count,
        };
      }
      const actualFlags = w.FPDFAnnot_GetFormFieldFlags(formHandle, annot);
      if (!params.ignoreReadOnly && (actualFlags & FPDF_FORMFLAG_READONLY) !== 0) {
        return { field: null, errorKind: 'readOnly', message: `Form field at index ${f.annotationIndex} is read-only.`, count };
      }

      if (f.type === FPDF_FORMFIELD_TEXTFIELD) {
        const wide = StringUtils.allocateUTF16(f.value ?? '');
        try {
          w.FORM_SetFocusedAnnot(formHandle, annot);
          w.FORM_SelectAllText(formHandle, pageHandle);
          w.FORM_ReplaceSelection(formHandle, pageHandle, wide);
          w.FORM_ForceToKillFocus(formHandle);
        } finally {
          StringUtils.freeUTF16(wide);
        }
      } else if (f.type === FPDF_FORMFIELD_CHECKBOX || f.type === FPDF_FORMFIELD_RADIOBUTTON) {
        const currentlyChecked = Boolean(w.FPDFAnnot_IsChecked(formHandle, annot));
        const wantChecked = Boolean(f.isChecked);
        if (currentlyChecked !== wantChecked) {
          _toggleWasmButtonWidget(formHandle, pageHandle, annot, wantChecked);
          w.FORM_ForceToKillFocus(formHandle);
          const afterToggle = Boolean(w.FPDFAnnot_IsChecked(formHandle, annot));
          if (afterToggle !== wantChecked) {
            return {
              field: null,
              errorKind: 'unsupported',
              message: `Button widget at index ${f.annotationIndex} could not be changed to ${wantChecked}.`,
              count,
            };
          }
        }
      } else if (f.type === FPDF_FORMFIELD_COMBOBOX) {
        const optCount = w.FPDFAnnot_GetOptionCount(formHandle, annot);
        const sel = Array.isArray(f.selectedIndices) ? f.selectedIndices : [];
        if (sel.length > 1) {
          return { field: null, errorKind: 'invalidArgument', message: 'Combo box supports at most one selected index.', count };
        }
        if (sel.length === 1) {
          const targetIdx = sel[0];
          if (targetIdx < 0 || targetIdx >= optCount) {
            return { field: null, errorKind: 'outOfRange', message: `Combo box option index ${targetIdx} is out of range (0..${optCount - 1}).`, count: optCount };
          }
          w.FORM_SetFocusedAnnot(formHandle, annot);
          w.FORM_SetIndexSelected(formHandle, pageHandle, targetIdx, 1);
          w.FORM_ForceToKillFocus(formHandle);
        } else if (f.value != null) {
          if ((actualFlags & FPDF_FORMFLAG_CHOICE_EDIT) === 0) {
            return { field: null, errorKind: 'invalidArgument', message: 'Cannot set custom text on a non-editable combo box.', count };
          }
          const text = String(f.value);
          const wide = text.length > 0 ? StringUtils.allocateUTF16(text) : 0;
          try {
            w.FORM_SetFocusedAnnot(formHandle, annot);
            w.FORM_SelectAllText(formHandle, pageHandle);
            // Backspace clears the selected option and marks the editable combo box modified.
            w.FORM_OnChar(formHandle, pageHandle, 0x08, 0);
            if (wide) {
              w.FORM_ReplaceSelection(formHandle, pageHandle, wide);
            }
            w.FORM_ForceToKillFocus(formHandle);
          } finally {
            if (wide) StringUtils.freeUTF16(wide);
          }
        }
      } else if (f.type === FPDF_FORMFIELD_LISTBOX) {
        const optCount = w.FPDFAnnot_GetOptionCount(formHandle, annot);
        const sel = Array.isArray(f.selectedIndices) ? f.selectedIndices : [];
        const multiSelect = (actualFlags & FPDF_FORMFLAG_CHOICE_MULTI_SELECT) !== 0;
        if (sel.length > 1 && !multiSelect) {
          return { field: null, errorKind: 'invalidArgument', message: 'Multiple selection is not enabled on this list box.', count };
        }
        const wanted = new Set();
        for (const idx of sel) {
          if (idx < 0 || idx >= optCount) {
            return { field: null, errorKind: 'outOfRange', message: `List box option index ${idx} is out of range (0..${optCount - 1}).`, count: optCount };
          }
          wanted.add(idx);
        }
        w.FORM_SetFocusedAnnot(formHandle, annot);
        for (let i = 0; i < optCount; i++) {
          const isSel = Boolean(w.FPDFAnnot_IsOptionSelected(formHandle, annot, i));
          const want = wanted.has(i);
          if (isSel !== want) {
            w.FORM_SetIndexSelected(formHandle, pageHandle, i, want ? 1 : 0);
          }
        }
        w.FORM_ForceToKillFocus(formHandle);
      } else {
        return { field: null, errorKind: 'unsupported', message: `Form field type ${f.type} is not editable.`, count };
      }

      const updated = _readFormField(formHandle, annot, f.annotationIndex);
      const affectedPageIndices = [params.pageIndex];
      if (updated && updated.controlCount > 1 && updated.name) {
        const totalPages = w.FPDF_GetPageCount(params.docHandle);
        for (let pIdx = 0; pIdx < totalPages; pIdx++) {
          if (pIdx === params.pageIndex) continue;
          const otherPage = w.FPDF_LoadPage(params.docHandle, pIdx);
          if (!otherPage) continue;
          try {
            const aCount = w.FPDFPage_GetAnnotCount(otherPage);
            for (let aIdx = 0; aIdx < aCount; aIdx++) {
              const otherAnnot = w.FPDFPage_GetAnnot(otherPage, aIdx);
              if (!otherAnnot) continue;
              try {
                if (w.FPDFAnnot_GetSubtype(otherAnnot) !== FPDF_ANNOT_WIDGET) continue;
                const otherName = _readFormUtf16((b, l) => w.FPDFAnnot_GetFormFieldName(formHandle, otherAnnot, b, l));
                if (otherName === updated.name) {
                  affectedPageIndices.push(pIdx);
                  break;
                }
              } finally {
                w.FPDFPage_CloseAnnot(otherAnnot);
              }
            }
          } finally {
            w.FPDF_ClosePage(otherPage);
          }
        }
      }
      return { field: updated, affectedPageIndices, errorKind: 'none', message: null, count };
    } finally {
      if (annot) w.FPDFPage_CloseAnnot(annot);
      w.FORM_OnBeforeClosePage(pageHandle, formHandle);
      w.FPDF_ClosePage(pageHandle);
    }
  });
}

function _snapshotWasmPageFormState(formHandle, pageHandle) {
  const w = Pdfium.wasmExports;
  const count = w.FPDFPage_GetAnnotCount(pageHandle);
  let out = '';
  for (let i = 0; i < count; i++) {
    const a = w.FPDFPage_GetAnnot(pageHandle, i);
    if (!a) continue;
    try {
      if (w.FPDFAnnot_GetSubtype(a) !== FPDF_ANNOT_WIDGET) continue;
      const type = w.FPDFAnnot_GetFormFieldType(formHandle, a);
      const aFlags = typeof w.FPDFAnnot_GetFlags === 'function' ? w.FPDFAnnot_GetFlags(a) : 0;
      out += `${i}:${type}:${aFlags}:`;
      if (type === FPDF_FORMFIELD_CHECKBOX || type === FPDF_FORMFIELD_RADIOBUTTON) {
        out += w.FPDFAnnot_IsChecked(formHandle, a) ? '1' : '0';
      } else if (type === FPDF_FORMFIELD_COMBOBOX || type === FPDF_FORMFIELD_LISTBOX) {
        const optCnt = w.FPDFAnnot_GetOptionCount(formHandle, a);
        for (let o = 0; o < optCnt; o++) {
          if (w.FPDFAnnot_IsOptionSelected(formHandle, a, o)) out += `${o},`;
        }
        out += _readFormUtf16((b, l) => w.FPDFAnnot_GetFormFieldValue(formHandle, a, b, l)) ?? '';
      } else if (type === FPDF_FORMFIELD_TEXTFIELD) {
        out += _readFormUtf16((b, l) => w.FPDFAnnot_GetFormFieldValue(formHandle, a, b, l)) ?? '';
      }
      out += ';';
    } finally {
      w.FPDFPage_CloseAnnot(a);
    }
  }
  return out;
}

function activateFormButton(params) {
  return _withDocumentOperation(params, async (lifetime) => {
    const formHandle = lifetime.formHandle;
    const formInfo = lifetime.formInfo;
    if (!formHandle || !formInfo) {
      return { uri: null, dest: null, namedAction: null, didModifyForm: false };
    }
    await _ensurePageAvailable(params.docHandle, params.pageIndex, lifetime);
    lifetime.assertOpen();
    const w = Pdfium.wasmExports;
    const pageHandle = w.FPDF_LoadPage(params.docHandle, params.pageIndex);
    if (!pageHandle) {
      throw new Error('Failed to load page.');
    }
    w.FORM_OnAfterLoadPage(pageHandle, formHandle);
    let annot = 0;
    try {
      const count = w.FPDFPage_GetAnnotCount(pageHandle);
      if (params.annotationIndex < 0 || params.annotationIndex >= count) {
        throw new Error(`Annotation index ${params.annotationIndex} out of range (0..${count - 1}).`);
      }
      annot = w.FPDFPage_GetAnnot(pageHandle, params.annotationIndex);
      if (!annot) {
        throw new Error(`Failed to load annotation at index ${params.annotationIndex}.`);
      }
      const rectPtr = w.malloc(16);
      try {
        if (!w.FPDFAnnot_GetRect(annot, rectPtr)) {
          return { uri: null, dest: null, namedAction: null, didModifyForm: false };
        }
        const f = new Float32Array(Pdfium.memory.buffer, rectPtr, 4);
        const cx = (f[0] + f[2]) / 2.0;
        const cy = (f[1] + f[3]) / 2.0;
        const beforeSnapshot = _snapshotWasmPageFormState(formHandle, pageHandle);
        const capture = { uri: null, dest: null, namedAction: null, didModifyForm: false };
        const added = [];
        const uint32 = new Uint32Array(Pdfium.memory.buffer, formInfo, 35);
        if (Pdfium.wasmTable && typeof Pdfium.addFunction === 'function') {
          const reg = (slot, fn, sig) => {
            const idx = Pdfium.addFunction(fn, sig);
            added.push({ slot, idx });
            uint32[slot] = idx;
          };
          reg(8, () => { capture.didModifyForm = true; }, 'vi');
          reg(12, (pThis, namePtr) => {
            if (namePtr) {
              capture.namedAction = StringUtils.utf8BytesToString(new Uint8Array(Pdfium.memory.buffer, namePtr, 256));
            }
          }, 'vii');
          reg(14, (pThis, uriPtr) => {
            if (uriPtr) {
              capture.uri = StringUtils.utf8BytesToString(new Uint8Array(Pdfium.memory.buffer, uriPtr, 2048));
            }
          }, 'vii');
          reg(15, (pThis, pageIndex, zoomMode, posPtr, posCount) => {
            if (pageIndex >= 0) {
              const destParams = [];
              if (posPtr && posCount > 0) {
                const floats = new Float32Array(Pdfium.memory.buffer, posPtr, posCount);
                for (let i = 0; i < posCount; i++) destParams.push(floats[i]);
              }
              capture.dest = { pageNumber: pageIndex + 1, zoomMode, params: destParams };
            }
          }, 'viiiii');
        }
        try {
          w.FORM_OnLButtonDown(formHandle, pageHandle, 0, cx, cy);
          w.FORM_OnLButtonUp(formHandle, pageHandle, 0, cx, cy);
          w.FORM_ForceToKillFocus(formHandle);
        } finally {
          const liveU32 = new Uint32Array(Pdfium.memory.buffer, formInfo, 35);
          for (const { slot, idx } of added) {
            liveU32[slot] = 0;
            Pdfium.removeFunction(idx);
          }
        }
        if (!capture.didModifyForm && _snapshotWasmPageFormState(formHandle, pageHandle) !== beforeSnapshot) {
          capture.didModifyForm = true;
        }
        return capture;
      } finally {
        w.free(rectPtr);
      }
    } finally {
      if (annot) w.FPDFPage_CloseAnnot(annot);
      w.FORM_OnBeforeClosePage(pageHandle, formHandle);
      w.FPDF_ClosePage(pageHandle);
    }
  });
}

/**
 *
 * @param {number} annot
 * @param {number} docHandle
 * @returns {number|null} Dest
 */
function _processAnnotDest(annot, docHandle) {
  const link = Pdfium.wasmExports.FPDFAnnot_GetLink(annot);

  // firstly check the direct dest
  const dest = Pdfium.wasmExports.FPDFLink_GetDest(docHandle, link);
  if (dest) return dest;

  const action = Pdfium.wasmExports.FPDFLink_GetAction(link);
  if (!action) return null;
  const PDFACTION_GOTO = 1;
  switch (Pdfium.wasmExports.FPDFAction_GetType(action)) {
    case PDFACTION_GOTO:
      return Pdfium.wasmExports.FPDFAction_GetDest(docHandle, action);
    default:
      return null;
  }
}

/**
 * @param {number} annot
 * @param {number} docHandle
 * @returns {string|null} URI
 */
function _processAnnotLink(annot, docHandle) {
  const link = Pdfium.wasmExports.FPDFAnnot_GetLink(annot);
  const action = Pdfium.wasmExports.FPDFLink_GetAction(link);
  if (!action) return null;
  const PDFACTION_URI = 3;
  switch (Pdfium.wasmExports.FPDFAction_GetType(action)) {
    case PDFACTION_URI:
      const size = Pdfium.wasmExports.FPDFAction_GetURIPath(docHandle, action, null, 0);
      const buf = Pdfium.wasmExports.malloc(size);
      Pdfium.wasmExports.FPDFAction_GetURIPath(docHandle, action, buf, size);
      const uri = StringUtils.utf8BytesToString(new Uint8Array(Pdfium.memory.buffer, buf, size));
      Pdfium.wasmExports.free(buf);
      return uri;
    default:
      return null;
  }
}

/// [PDF 32000-1:2008, 12.3.2.2 Explicit Destinations, Table 151](https://opensource.adobe.com/dc-acrobat-sdk-docs/pdfstandards/PDF32000_2008.pdf#page=374)
const pdfDestCommands = ['unknown', 'xyz', 'fit', 'fitH', 'fitV', 'fitR', 'fitB', 'fitBH', 'fitBV'];

/**
 * @param {number} dest
 * @param {number} docHandle
 * @returns {PdfDest|null}
 */
function _pdfDestFromDest(dest, docHandle) {
  if (dest === 0) return null;
  const buf = Pdfium.wasmExports.malloc(40);
  const pageIndex = Pdfium.wasmExports.FPDFDest_GetDestPageIndex(docHandle, dest);
  const type = Pdfium.wasmExports.FPDFDest_GetView(dest, buf, buf + 4);
  const [count] = new Int32Array(Pdfium.memory.buffer, buf, 1);
  const params = Array.from(new Float32Array(Pdfium.memory.buffer, buf + 4, count));
  Pdfium.wasmExports.free(buf);
  if (type !== 0) {
    return {
      pageIndex,
      command: pdfDestCommands[type],
      params,
    };
  }
  return null;
}

/**
 * Install the system font info in PDFium.
 */
async function _installFontMapper() {
  if (pdfFontMapper) return;
  const fontMapper = new PdfFontMapper();
  fontMapper.install();
  pdfFontMapper = fontMapper;
  Pdfium.wasmExports.FPDF_SetSystemFontInfo(fontMapper.sysFontInfo);
  await _reloadFontCache();
}

let fontCacheQueue = Promise.resolve();

function _withFontCache(operation) {
  const result = fontCacheQueue.then(operation);
  fontCacheQueue = result.catch(() => {});
  return result;
}

function _reloadFontCache() {
  return _withFontCache(async () => {
    const mapper = pdfFontMapper;
    if (!mapper) return;
    const changes = await PdfFontPersistentCache.instance.loadChanges(mapper.persistedRevisions, mapper.persistedGeneration);
    if (!changes) return;
    const revisions = new Map(changes.revisions.map(({ face, revision }) => [face, revision]));
    let aliasesChanged = changes.fonts.length !== 0;
    for (const face of mapper.persistedRevisions.keys()) {
      if (!revisions.has(face)) {
        mapper.removeFontData(face);
        aliasesChanged = true;
      }
    }
    for (const font of changes.fonts) mapper.addFontData(font);
    if (aliasesChanged) mapper.rebuildAliases();
    mapper.persistedRevisions = revisions;
    mapper.persistedGeneration = changes.generation;
  });
}

/**
 * Reload fonts into the current mapper.
 */
async function reloadFonts() {
  console.log('Reloading fonts in PDFium font mapper...');
  await _reloadFontCache();
  return { message: 'Fonts reloaded' };
}
let pdfFontMapper = null;

const fontNamesToIgnore = {
  Symbol: true,
  ZapfDingbats: true,
};

class PdfFontPersistentCache {
  static instance = new PdfFontPersistentCache();

  constructor() {
    this.dbName = 'pdfrx.fonts';
    this.storeName = 'fonts';
    this.revisionsStoreName = 'font-revisions';
    this.metadataStoreName = 'font-metadata';
    this.dbPromise = null;
    this.connectionGeneration = 0;
  }

  async open() {
    if (this.dbPromise) return this.dbPromise;
    if (!self.indexedDB) {
      this.dbPromise = Promise.resolve(null);
      return this.dbPromise;
    }
    let blocked = false;
    this.dbPromise = new Promise((resolve, reject) => {
      const request = indexedDB.open(this.dbName, 2);
      request.onupgradeneeded = () => {
        const db = request.result;
        if (!db.objectStoreNames.contains(this.storeName)) {
          db.createObjectStore(this.storeName, { keyPath: 'face' });
        }
        if (!db.objectStoreNames.contains(this.metadataStoreName)) {
          db.createObjectStore(this.metadataStoreName, { keyPath: 'key' }).put({ key: 'revision', value: 1 });
        }
        if (!db.objectStoreNames.contains(this.revisionsStoreName)) {
          const revisions = db.createObjectStore(this.revisionsStoreName, { keyPath: 'face' });
          const cursorRequest = request.transaction.objectStore(this.storeName).openKeyCursor();
          cursorRequest.onsuccess = () => {
            const cursor = cursorRequest.result;
            if (!cursor) return;
            revisions.put({ face: cursor.key, revision: 1 });
            cursor.continue();
          };
        }
      };
      request.onsuccess = () => {
        const db = request.result;
        if (blocked) {
          db.close();
          this.dbPromise = null;
          return;
        }
        this.connectionGeneration++;
        db.onversionchange = () => {
          db.close();
          this.dbPromise = null;
        };
        resolve(db);
      };
      request.onerror = () => {
        this.dbPromise = null;
        reject(request.error);
      };
      request.onblocked = () => {
        blocked = true;
        console.warn(`Opening IndexedDB ${this.dbName} was blocked; keeping fonts in memory.`);
        resolve(null);
      };
    }).catch((error) => {
      this.dbPromise = null;
      console.warn('Failed to open font cache database:', error);
      return null;
    });
    return this.dbPromise;
  }

  async loadChanges(knownRevisions, knownGeneration) {
    const db = await this.open();
    if (!db) return null;
    const generation = this.connectionGeneration;
    const previous = knownGeneration === generation ? knownRevisions : new Map();
    return new Promise((resolve, reject) => {
      const transaction = db.transaction([this.storeName, this.revisionsStoreName], 'readonly');
      const fonts = [];
      let revisions = [];
      const request = transaction.objectStore(this.revisionsStoreName).getAll();
      request.onsuccess = () => {
        revisions = request.result ?? [];
        for (const { face, revision } of revisions) {
          if (previous.get(face) === revision) continue;
          const fontRequest = transaction.objectStore(this.storeName).get(face);
          fontRequest.onsuccess = () => {
            if (fontRequest.result) fonts.push(fontRequest.result);
          };
        }
      };
      transaction.oncomplete = () => resolve({ fonts, revisions, generation });
      transaction.onerror = () => reject(transaction.error);
      transaction.onabort = () => reject(transaction.error);
    }).catch((error) => {
      console.warn('Failed to load cached fonts:', error);
      return null;
    });
  }

  async put({ face, data, resolvedFace }) {
    const db = await this.open();
    if (!db) return null;
    return new Promise((resolve, reject) => {
      const transaction = db.transaction(
        [this.storeName, this.revisionsStoreName, this.metadataStoreName], 'readwrite');
      const revisions = transaction.objectStore(this.revisionsStoreName);
      const metadata = transaction.objectStore(this.metadataStoreName);
      const request = metadata.get('revision');
      let revision;
      request.onsuccess = () => {
        revision = (request.result?.value ?? 1) + 1;
        metadata.put({ key: 'revision', value: revision });
        // IndexedDB snapshots the bytes; avoid an additional whole-font copy here.
        transaction.objectStore(this.storeName).put({ face, resolvedFace, data });
        revisions.put({ face, revision });
      };
      transaction.oncomplete = () => resolve(revision);
      transaction.onerror = () => reject(transaction.error);
      transaction.onabort = () => reject(transaction.error);
    }).catch((error) => {
      console.warn(`Failed to store cached font "${face}":`, error);
      return null;
    });
  }

  async clear() {
    const db = await this.open();
    if (!db) return;
    return new Promise((resolve, reject) => {
      const transaction = db.transaction([this.storeName, this.revisionsStoreName], 'readwrite');
      transaction.objectStore(this.storeName).clear();
      transaction.objectStore(this.revisionsStoreName).clear();
      transaction.oncomplete = () => resolve();
      transaction.onerror = () => reject(transaction.error);
      transaction.onabort = () => reject(transaction.error);
    }).catch((error) => {
      console.warn('Failed to clear cached fonts:', error);
    });
  }
}

// Only alias entries and live PDFium handles own a payload.
class PdfFontPayloadPool {
  constructor() {
    this.buckets = new Map();
  }

  intern(data) {
    const bytes = data instanceof ArrayBuffer
      ? new Uint8Array(data)
      : new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    let hash = 2166136261;
    for (const byte of bytes) hash = Math.imul(hash ^ byte, 16777619) >>> 0;
    const key = `${bytes.byteLength}:${hash}`;
    const bucket = this.buckets.get(key) ?? new Set();
    for (const source of bucket) {
      if (source.data.every((byte, index) => byte === bytes[index])) return source;
    }
    const source = { data: new Uint8Array(bytes), references: 0, key };
    bucket.add(source);
    this.buckets.set(key, bucket);
    return source;
  }

  retain(source) {
    source.references++;
  }

  release(source) {
    if (--source.references !== 0) return;
    const bucket = this.buckets.get(source.key);
    bucket.delete(source);
    if (bucket.size === 0) this.buckets.delete(source.key);
  }
}

class PdfFontMapper {
  constructor() {
    this.sysFontInfo = Pdfium.wasmExports.malloc(9 * 4);
    new Int32Array(Pdfium.memory.buffer, this.sysFontInfo, 9).fill(0);
    new Int32Array(Pdfium.memory.buffer, this.sysFontInfo, 1)[0] = 2;
    this.missingFonts = Object.create(null);
    this.cachedFontsByFace = Object.create(null);
    this.mappedFonts = Object.create(null);
    this.aliases = Object.create(null);
    this.payloads = new PdfFontPayloadPool();
    this.persistedRevisions = new Map();
    this.persistedGeneration = null;
    this.functionPointers = [];
    this.nextMappedFontHandle = 1;
  }

  install() {
    const sysFontInfo = new Int32Array(Pdfium.memory.buffer, this.sysFontInfo, 9);
    sysFontInfo[3] = this._addFunction(
      (pThis, weight, bItalic, charset, pitchFamily, face, bExact) =>
        this.mapFont(pThis, weight, bItalic, charset, pitchFamily, face, bExact),
      'iiiiiiii'
    );
    sysFontInfo[5] = this._addFunction(
      (pThis, hFont, table, buffer, bufSize) => this.getFontData(pThis, hFont, table, buffer, bufSize),
      'iiiiii'
    );
    sysFontInfo[6] = this._addFunction((pThis, hFont, buffer, bufSize) => this.getFaceName(pThis, hFont, buffer, bufSize), 'iiiii');
    sysFontInfo[7] = this._addFunction((pThis, hFont) => this.getFontCharset(pThis, hFont), 'iii');
    sysFontInfo[8] = this._addFunction((pThis, hFont) => this.deleteFont(pThis, hFont), 'vii');
  }

  dispose() {
    this.clear();
    for (const handle of Object.keys(this.mappedFonts)) this.deleteFont(0, handle);
    for (const pointer of this.functionPointers) {
      Pdfium.removeFunction(pointer);
    }
    this.functionPointers = [];
    Pdfium.wasmExports.free(this.sysFontInfo);
  }

  _addFunction(func, sig) {
    const pointer = Pdfium.addFunction(func, sig);
    this.functionPointers.push(pointer);
    return pointer;
  }

  addFontData({ face, data, resolvedFace }) {
    const source = this.payloads.intern(data);
    const previous = this.cachedFontsByFace[face];
    const font = previous?.face === face && previous.source === source && previous.resolvedFace === resolvedFace
      ? previous
      : { face, resolvedFace, source, data: source.data, charset: null };
    if (previous !== font) {
      this.payloads.retain(source);
      if (previous) this._removeAlias(previous);
      this.cachedFontsByFace[face] = font;
      if (previous) this.payloads.release(previous.source);
    }
    this._addAlias(font);
    delete this.missingFonts[face];
    delete lastMissingFonts[face];
  }

  _addAlias(font) {
    if (!font.resolvedFace || font.resolvedFace === font.face) return;
    const aliases = this.aliases[font.resolvedFace] ?? { owners: new Map(), font };
    aliases.owners.delete(font.face);
    aliases.owners.set(font.face, font);
    aliases.font = font;
    this.aliases[font.resolvedFace] = aliases;
  }

  _removeAlias(font) {
    const aliases = this.aliases[font.resolvedFace];
    if (!aliases || aliases.owners.get(font.face) !== font) return;
    aliases.owners.delete(font.face);
    if (aliases.owners.size === 0) delete this.aliases[font.resolvedFace];
    else if (aliases.font === font) {
      for (const remaining of aliases.owners.values()) aliases.font = remaining;
    }
  }

  rebuildAliases() {
    this.aliases = Object.create(null);
    // Match IndexedDB's face ordering without rereading unchanged payloads.
    for (const face of Object.keys(this.cachedFontsByFace).sort()) this._addAlias(this.cachedFontsByFace[face]);
  }

  removeFontData(face) {
    const font = this.cachedFontsByFace[face];
    if (!font) return;
    this._removeAlias(font);
    delete this.cachedFontsByFace[face];
    this.payloads.release(font.source);
  }

  clear() {
    for (const font of Object.values(this.cachedFontsByFace)) this.payloads.release(font.source);
    this.cachedFontsByFace = Object.create(null);
    this.aliases = Object.create(null);
    this.missingFonts = Object.create(null);
    this.persistedRevisions.clear();
    this.persistedGeneration = null;
  }

  getAndClearMissingFonts() {
    const result = this.missingFonts;
    this.missingFonts = Object.create(null);
    return result;
  }

  mapFont(_pThis, weight, bItalic, charset, pitchFamily, face, bExact) {
    const faceName = StringUtils.utf8BytesToString(new Uint8Array(Pdfium.memory.buffer, face));
    const cachedFont = this.cachedFontsByFace[faceName] ?? this.aliases[faceName]?.font;
    if (cachedFont) {
      cachedFont.charset ??= charset;
      if (bExact) new Int32Array(Pdfium.memory.buffer, bExact, 1)[0] = 1;
      return this._createMappedFontHandle(cachedFont);
    }
    if (!fontNamesToIgnore[faceName]) {
      this.missingFonts[faceName] = {
        face: faceName,
        weight: weight,
        italic: !!bItalic,
        charset: charset,
        pitchFamily: pitchFamily,
      };
      lastMissingFonts[faceName] = this.missingFonts[faceName];
    }
    return 0;
  }

  getFontData(_pThis, hFont, table, buffer, bufSize) {
    const font = this.mappedFonts[hFont];
    if (!font) return 0;
    const data = table === 0 ? font.data : getFontTableData(font.data, table);
    if (!data) return 0;
    if (!buffer || bufSize < data.byteLength) return data.byteLength;
    new Uint8Array(Pdfium.memory.buffer, buffer, data.byteLength).set(data);
    return data.byteLength;
  }

  getFaceName(_pThis, hFont, buffer, bufSize) {
    const font = this.mappedFonts[hFont];
    if (!font) return 0;
    const name = font.resolvedFace ?? font.face;
    const length = StringUtils.lengthBytesUTF8(name) + 1;
    if (!buffer || bufSize < length) return length;
    StringUtils.stringToUtf8Bytes(name, new Uint8Array(Pdfium.memory.buffer, buffer, length));
    return length;
  }

  getFontCharset(_pThis, hFont) {
    const font = this.mappedFonts[hFont];
    return font?.charset ?? 1;
  }

  deleteFont(_pThis, hFont) {
    const font = this.mappedFonts[hFont];
    if (!font) return;
    delete this.mappedFonts[hFont];
    this.payloads.release(font.source);
  }

  _createMappedFontHandle(font) {
    const handle = this.nextMappedFontHandle++;
    this.mappedFonts[handle] = font;
    this.payloads.retain(font.source);
    return handle;
  }
}

function getFontTableData(data, table) {
  const fontOffset = getFontOffset(data);
  if (fontOffset === null || fontOffset + 12 > data.byteLength) return null;
  const numTables = readUint16(data, fontOffset + 4);
  let tableRecordOffset = fontOffset + 12;
  for (let i = 0; i < numTables; i++) {
    if (tableRecordOffset + 16 > data.byteLength) return null;
    if (readUint32(data, tableRecordOffset) === table) {
      const offset = readUint32(data, tableRecordOffset + 8);
      const length = readUint32(data, tableRecordOffset + 12);
      if (offset + length > data.byteLength) return null;
      return data.subarray(offset, offset + length);
    }
    tableRecordOffset += 16;
  }
  return null;
}

function getFontOffset(data) {
  if (data.byteLength < 12) return null;
  const ttcTag = 0x74746366;
  if (readUint32(data, 0) !== ttcTag) return 0;
  if (data.byteLength < 16) return null;
  const numFonts = readUint32(data, 8);
  if (numFonts < 1) return null;
  const offset = readUint32(data, 12);
  if (offset >= data.byteLength) return null;
  return offset;
}

function readUint16(data, offset) {
  return (data[offset] << 8) | data[offset + 1];
}

function readUint32(data, offset) {
  return (data[offset] << 24) | (data[offset + 1] << 16) | (data[offset + 2] << 8) | data[offset + 3];
}

/**
 * Add font data to the font cache.
 * @param {{face: string, data: ArrayBuffer, resolvedFace: string|undefined}} params
 */
function addFontData(params) {
  return _withFontCache(async () => {
    const { face, data, resolvedFace } = params;
    pdfFontMapper?.addFontData({ face, data, resolvedFace });
    const storedData = pdfFontMapper?.cachedFontsByFace[face].data ?? data;
    const revision = await PdfFontPersistentCache.instance.put({ face, data: storedData, resolvedFace });
    if (revision != null && pdfFontMapper) {
      const generation = PdfFontPersistentCache.instance.connectionGeneration;
      if (pdfFontMapper.persistedRevisions.size === 0) pdfFontMapper.persistedGeneration = generation;
      else if (pdfFontMapper.persistedGeneration !== generation) pdfFontMapper.persistedGeneration = null;
      pdfFontMapper.persistedRevisions.set(face, revision);
    }
    return { message: `Font ${face} added`, face };
  });
}

function clearAllFontData() {
  return _withFontCache(async () => {
    pdfFontMapper?.clear();
    await PdfFontPersistentCache.instance.clear();
    return { message: 'All font data cleared' };
  });
}

/**
 * Assemble the document (apply page manipulations if any)
 * @param {{docHandle: number, pageIndices: number[]|undefined, importedPages: Object.<number, {docHandle: number, pageNumber: number}>|undefined, rotations: (number|null)[]|undefined}} params
 * @returns {{modified: boolean}}
 */
function assemble(params) {
  _getDocumentLifetime(params);
  for (const imported of Object.values(params.importedPages ?? {})) _getDocumentLifetime(imported);
  const { docHandle, pageIndices, importedPages, rotations } = params;

  // If no page indices specified, no modifications needed
  if (!pageIndices) {
    return { modified: false };
  }

  const originalLength = Pdfium.wasmExports.FPDF_GetPageCount(docHandle);

  // Validate the complete request before deleting or moving any existing pages.
  for (let i = 0; i < pageIndices.length; i++) {
    const index = pageIndices[i];
    if (!Number.isInteger(index) || index >= originalLength) {
      throw new Error(`Invalid source page index ${index}`);
    }
    if (index < 0) {
      const source = importedPages?.[index];
      if (!source || !disposers[source.docHandle] || !Number.isInteger(source.pageNumber) ||
          source.pageNumber < 0 || source.pageNumber >= Pdfium.wasmExports.FPDF_GetPageCount(source.docHandle)) {
        throw new Error(`Invalid imported page for index ${index}`);
      }
    }
  }
  if (rotations && (rotations.length !== pageIndices.length ||
      rotations.some(rotation => rotation != null && (!Number.isInteger(rotation) || rotation < 0 || rotation > 3)))) {
    throw new Error('Invalid page rotations');
  }

  // Check if there are any changes
  let hasChanges = pageIndices.length !== originalLength;
  if (!hasChanges) {
    for (let i = 0; i < pageIndices.length; i++) {
      if (pageIndices[i] !== i) {
        hasChanges = true;
        break;
      }
    }
  }

  // Check for rotation changes
  if (!hasChanges && rotations) {
    for (let i = 0; i < rotations.length; i++) {
      if (rotations[i] != null) {
        hasChanges = true;
        break;
      }
    }
  }

  if (!hasChanges) {
    return { modified: false };
  }

  // Perform the shuffle using the PDFium page manipulation functions
  _shuffleInPlaceAccordingToIndices(docHandle, pageIndices, originalLength, importedPages);

  // Apply rotations if specified
  if (rotations) {
    for (let i = 0; i < rotations.length; i++) {
      const rotation = rotations[i];
      if (rotation != null) {
        const page = Pdfium.wasmExports.FPDF_LoadPage(docHandle, i);
        if (!page) throw new Error(`Cannot load page ${i} to apply assembly rotation`);
        try {
          Pdfium.wasmExports.FPDFPage_SetRotation(page, rotation);
        } finally {
          Pdfium.wasmExports.FPDF_ClosePage(page);
        }
      }
    }
  }

  return { modified: true };
}

/**
 * Internal class to track page tokens during shuffling
 */
class _ArrayOfItemsToken {
  /**
   * @param {number|null} originalIndex
   * @param {boolean} isOriginal
   */
  constructor(originalIndex, isOriginal) {
    this.originalIndex = originalIndex;
    this.isOriginal = isOriginal;
  }
}

/**
 * Shuffle pages in place according to the given list of resulting item indices
 * @param {number} docHandle Document handle
 * @param {number[]} resultingItemIndices Array of page indices representing the desired order
 * @param {number} originalLength Original number of pages
 * @param {Object.<number, {docHandle: number, pageNumber: number}>|undefined} importedPages Map of negative indices to import info
 */
function _shuffleInPlaceAccordingToIndices(docHandle, resultingItemIndices, originalLength, importedPages) {
  if (resultingItemIndices.length === 0) {
    if (originalLength > 0) {
      _removePages(docHandle, 0, originalLength);
    }
    return;
  }

  const tokens = [];
  for (let i = 0; i < originalLength; i++) {
    tokens.push(new _ArrayOfItemsToken(i, true));
  }

  // Count usage of each original page
  const usageCounts = new Array(originalLength).fill(0);
  for (let i = 0; i < resultingItemIndices.length; i++) {
    const index = resultingItemIndices[i];
    if (index >= 0) {
      if (index >= originalLength) {
        throw new Error(`resultingItemIndices[${i}] = ${index} is out of range for current length ${originalLength}`);
      }
      usageCounts[index]++;
    }
  }

  // Remove unused pages (from end to beginning to maintain indices)
  for (let i = originalLength - 1; i >= 0; i--) {
    if (usageCounts[i] === 0) {
      _removePages(docHandle, i, 1);
      tokens.splice(i, 1);
    }
  }

  const placedCounts = new Array(originalLength).fill(0);
  let currentIndex = 0;

  while (currentIndex < resultingItemIndices.length) {
    if (currentIndex > tokens.length) {
      throw new Error(`Destination index ${currentIndex} is out of range for current length ${tokens.length}.`);
    }

    const target = resultingItemIndices[currentIndex];
    if (target >= 0) {
      const isFirst = placedCounts[target] === 0;
      if (isFirst) {
        // Find the original page
        let fromIndex = -1;
        for (let i = 0; i < tokens.length; i++) {
          if (tokens[i].originalIndex === target && tokens[i].isOriginal) {
            fromIndex = i;
            break;
          }
        }
        if (fromIndex === -1) {
          throw new Error(`Item at index ${target} could not be found for initial placement.`);
        }

        // Try to find consecutive pages to move as a chunk
        let chunkLength = 1;
        while (currentIndex + chunkLength < resultingItemIndices.length && fromIndex + chunkLength < tokens.length) {
          const nextTarget = resultingItemIndices[currentIndex + chunkLength];
          if (nextTarget < 0 || placedCounts[nextTarget] > 0) break;
          const nextToken = tokens[fromIndex + chunkLength];
          if (!nextToken.isOriginal || nextToken.originalIndex !== nextTarget) break;
          chunkLength++;
        }

        let placementIndex = currentIndex;
        if (fromIndex !== currentIndex) {
          const removalIndices = [];
          for (let offset = 0; offset < chunkLength; offset++) {
            removalIndices.push(fromIndex + offset);
          }

          _movePages(docHandle, fromIndex, currentIndex, chunkLength);

          // Update tokens
          const removedTokens = [];
          for (let i = removalIndices.length - 1; i >= 0; i--) {
            removedTokens.unshift(tokens.splice(removalIndices[i], 1)[0]);
          }

          let insertIndex = currentIndex;
          for (const index of removalIndices) {
            if (index < currentIndex) {
              insertIndex--;
            }
          }
          if (insertIndex < 0) insertIndex = 0;
          if (insertIndex > tokens.length) insertIndex = tokens.length;
          tokens.splice(insertIndex, 0, ...removedTokens);
          placementIndex = insertIndex;
        }

        for (let offset = 0; offset < chunkLength; offset++) {
          const token = tokens[placementIndex + offset];
          if (token.originalIndex !== null) {
            placedCounts[token.originalIndex]++;
          }
        }
        currentIndex += chunkLength;
        continue;
      } else {
        // Duplicate page
        let sourceIndex = -1;
        for (let i = 0; i < tokens.length; i++) {
          if (tokens[i].originalIndex === target) {
            sourceIndex = i;
            break;
          }
        }
        if (sourceIndex === -1) {
          throw new Error(`Item at index ${target} could not be found for duplication.`);
        }
        _duplicatePages(docHandle, sourceIndex, currentIndex, 1);
        tokens.splice(currentIndex, 0, new _ArrayOfItemsToken(target, false));
        placedCounts[target]++;
      }
    } else {
      // Negative index means importing from another document
      if (!importedPages || !importedPages[target]) {
        throw new Error(`Imported page info not found for negative index ${target}`);
      }
      const importInfo = importedPages[target];
      _insertImportedPage(docHandle, importInfo.docHandle, importInfo.pageNumber, currentIndex);
      tokens.splice(currentIndex, 0, new _ArrayOfItemsToken(null, false));
    }
    currentIndex++;
  }

  const expectedLength = resultingItemIndices.length;
  if (tokens.length > expectedLength) {
    const extra = tokens.length - expectedLength;
    _removePages(docHandle, expectedLength, extra);
    tokens.splice(expectedLength, extra);
  } else if (tokens.length < expectedLength) {
    throw new Error(`Internal length mismatch after shuffling (expected ${expectedLength}, got ${tokens.length}).`);
  }
}

/**
 * Move pages within a document
 * @param {number} docHandle Document handle
 * @param {number} fromIndex Starting index of pages to move
 * @param {number} toIndex Destination index
 * @param {number} count Number of pages to move
 */
function _movePages(docHandle, fromIndex, toIndex, count) {
  const pageIndices = Pdfium.wasmExports.malloc(count * 4); // Int32 array
  const pageIndicesView = new Int32Array(Pdfium.memory.buffer, pageIndices, count);
  for (let i = 0; i < count; i++) {
    pageIndicesView[i] = fromIndex + i;
  }
  try {
    if (!Pdfium.wasmExports.FPDF_MovePages(docHandle, pageIndices, count, toIndex)) {
      throw new Error('FPDF_MovePages failed during assembly');
    }
  } finally {
    Pdfium.wasmExports.free(pageIndices);
  }
}

/**
 * Remove pages from a document
 * @param {number} docHandle Document handle
 * @param {number} index Starting index
 * @param {number} count Number of pages to remove
 */
function _removePages(docHandle, index, count) {
  for (let i = count - 1; i >= 0; i--) {
    Pdfium.wasmExports.FPDFPage_Delete(docHandle, index + i);
  }
}

/**
 * Duplicate pages within a document
 * @param {number} docHandle Document handle
 * @param {number} fromIndex Index of page to duplicate
 * @param {number} toIndex Destination index for the duplicate
 * @param {number} count Number of pages to duplicate
 */
function _duplicatePages(docHandle, fromIndex, toIndex, count) {
  const pageIndices = Pdfium.wasmExports.malloc(count * 4); // Int32 array
  const pageIndicesView = new Int32Array(Pdfium.memory.buffer, pageIndices, count);
  for (let i = 0; i < count; i++) {
    pageIndicesView[i] = fromIndex + i;
  }
  try {
    if (!Pdfium.wasmExports.FPDF_ImportPagesByIndex(docHandle, docHandle, pageIndices, count, toIndex)) {
      throw new Error('FPDF_ImportPagesByIndex failed during assembly');
    }
  } finally {
    Pdfium.wasmExports.free(pageIndices);
  }
}

/**
 * Insert a page from another document
 * @param {number} destDocHandle Destination document handle
 * @param {number} srcDocHandle Source document handle
 * @param {number} srcPageIndex Source page index (0-based)
 * @param {number} destIndex Destination index
 */
function _insertImportedPage(destDocHandle, srcDocHandle, srcPageIndex, destIndex) {
  const pageIndices = Pdfium.wasmExports.malloc(4); // Int32 for one page
  const pageIndicesView = new Int32Array(Pdfium.memory.buffer, pageIndices, 1);
  pageIndicesView[0] = srcPageIndex;
  try {
    if (!Pdfium.wasmExports.FPDF_ImportPagesByIndex(destDocHandle, srcDocHandle, pageIndices, 1, destIndex)) {
      throw new Error('FPDF_ImportPagesByIndex failed during assembly');
    }
  } finally {
    Pdfium.wasmExports.free(pageIndices);
  }
}

/**
 * Encode PDF document to bytes
 * @param {{docHandle: number, incremental: boolean, removeSecurity: boolean}} params
 * @returns {{data: ArrayBuffer}}
 */
function encodePdf(params) {
  _getDocumentLifetime(params);
  const { docHandle, incremental = false, removeSecurity = false } = params;

  let buffer = new Uint8Array(1024 * 1024); // Start with 1MB buffer
  let totalSize = 0;

  // Create a callback function that will be called by PDFium to write data
  const writeCallback = Pdfium.addFunction((pThis, pData, size) => {
    void pThis; // Suppress unused parameter warning

    // Grow buffer if needed
    if (totalSize + size > buffer.length) {
      const newSize = Math.max(buffer.length * 2, totalSize + size);
      const newBuffer = new Uint8Array(newSize);
      newBuffer.set(buffer.subarray(0, totalSize));
      buffer = newBuffer;
    }

    // Copy data directly into buffer
    const chunk = new Uint8Array(Pdfium.memory.buffer, pData, size);
    buffer.set(chunk, totalSize);
    totalSize += size;

    return size;
  }, 'iiii');

  try {
    const fileWriteSize = 8; // sizeof(FPDF_FILEWRITE): version(4) + WriteBlock(4)
    const fileWrite = Pdfium.wasmExports.malloc(fileWriteSize);
    const fileWriteView = new Int32Array(Pdfium.memory.buffer, fileWrite, 2);
    fileWriteView[0] = 1; // version
    fileWriteView[1] = writeCallback; // WriteBlock function pointer

    // Determine flags based on parameters
    let flags;
    if (removeSecurity) {
      flags = 3; // FPDF_SAVE_NO_SECURITY(3)
    } else {
      flags = incremental ? 1 : 2; // FPDF_INCREMENTAL(1) or FPDF_NO_INCREMENTAL(2)
    }

    const result = Pdfium.wasmExports.FPDF_SaveAsCopy(docHandle, fileWrite, flags);
    Pdfium.wasmExports.free(fileWrite);

    if (!result) {
      throw new Error('FPDF_SaveAsCopy failed');
    }

    // Trim to the bytes actually written: subarray would keep the whole
    // (over-allocated, zero-padded) buffer alive behind combined.buffer.
    const combined = buffer.slice(0, totalSize);

    return {
      result: { data: combined.buffer },
      transfer: [combined.buffer],
    };
  } finally {
    Pdfium.removeFunction(writeCallback);
  }
}

/**
 * Create a new empty PDF document
 * @returns {PdfDocument|PdfError}
 */
function createNewDocument() {
  const docHandle = Pdfium.wasmExports.FPDF_CreateNewDocument();
  return _loadDocument(docHandle, false, () => {});
}

/**
 * Create a PDF document from JPEG data
 * @param {Object} params Parameters object
 * @param {ArrayBuffer} params.jpegData JPEG image data
 * @param {number} params.width Page width in PDF units
 * @param {number} params.height Page height in PDF units
 * @returns {PdfDocument|PdfError}
 */
function createDocumentFromJpegData(params) {
  const { jpegData, width, height } = params;

  if (!jpegData || !(jpegData instanceof ArrayBuffer)) {
    return { errorCode: -1, errorCodeStr: 'Invalid JPEG data' };
  }
  if (typeof width !== 'number' || width <= 0) {
    return { errorCode: -1, errorCodeStr: 'Invalid width' };
  }
  if (typeof height !== 'number' || height <= 0) {
    return { errorCode: -1, errorCodeStr: 'Invalid height' };
  }

  // Create a new PDF document
  const docHandle = Pdfium.wasmExports.FPDF_CreateNewDocument();
  if (!docHandle) {
    return { errorCode: -1, errorCodeStr: 'Failed to create PDF document' };
  }

  // Create a new page
  const pageHandle = Pdfium.wasmExports.FPDFPage_New(docHandle, 0, width, height);
  if (!pageHandle) {
    Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
    return { errorCode: -1, errorCodeStr: 'Failed to create PDF page' };
  }

  // Create an image object
  const imageObj = Pdfium.wasmExports.FPDFPageObj_NewImageObj(docHandle);
  if (!imageObj) {
    Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
    return { errorCode: -1, errorCodeStr: 'Failed to create image object' };
  }

  // Create a FPDF_FILEACCESS structure in WASM memory
  const fileAccessSize = 12; // sizeof(FPDF_FILEACCESS) - 3 pointers (each 4 bytes in wasm32)
  const fileAccessPtr = Pdfium.wasmExports.malloc(fileAccessSize);
  if (!fileAccessPtr) {
    Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
    return { errorCode: -1, errorCodeStr: 'Failed to allocate file access structure' };
  }

  // Set up file access structure
  const fa = new Uint32Array(Pdfium.memory.buffer, fileAccessPtr, fileAccessSize >> 2);
  fa[0] = jpegData.byteLength; // m_FileLen
  const getBlockCallback = (param, position, pBuf, size) => {
    const toCopy = Math.min(size, jpegData.byteLength - position);
    const src = new Uint8Array(jpegData, position, toCopy);
    const dst = new Uint8Array(Pdfium.memory.buffer, pBuf, toCopy);
    dst.set(src);
    return toCopy;
  };
  const callbackIndex = Pdfium.addFunction(getBlockCallback, 'iiiii');
  fa[1] = callbackIndex; // m_GetBlock function pointer

  // Allocate page array (pointer to single page handle)
  const pageArrayPtr = Pdfium.wasmExports.malloc(4);
  if (!pageArrayPtr) {
    Pdfium.removeFunction(callbackIndex);
    Pdfium.wasmExports.free(fileAccessPtr);
    Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
    return { errorCode: -1, errorCodeStr: 'Failed to allocate page array' };
  }
  new Int32Array(Pdfium.memory.buffer, pageArrayPtr, 1)[0] = pageHandle;

  // Load JPEG data into the image object
  const loadResult = Pdfium.wasmExports.FPDFImageObj_LoadJpegFileInline(pageArrayPtr, 1, imageObj, fileAccessPtr);
  Pdfium.wasmExports.free(pageArrayPtr);
  Pdfium.removeFunction(callbackIndex);
  Pdfium.wasmExports.free(fileAccessPtr);

  if (!loadResult) {
    Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
    return { errorCode: -1, errorCodeStr: 'Failed to load JPEG data into image object' };
  }

  // Set image transformation matrix to fill the page
  const setMatrixResult = Pdfium.wasmExports.FPDFImageObj_SetMatrix(
    imageObj,
    width,  // a (horizontal scaling)
    0,      // b (horizontal skewing)
    0,      // c (vertical skewing)
    height, // d (vertical scaling)
    0,      // e (horizontal translation)
    0       // f (vertical translation)
  );

  if (!setMatrixResult) {
    Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
    return { errorCode: -1, errorCodeStr: 'Failed to set image matrix' };
  }

  // Insert the image object into the page
  Pdfium.wasmExports.FPDFPage_InsertObject(pageHandle, imageObj);

  // Generate page content
  const generateResult = Pdfium.wasmExports.FPDFPage_GenerateContent(pageHandle);
  if (!generateResult) {
    Pdfium.wasmExports.FPDF_ClosePage(pageHandle);
    Pdfium.wasmExports.FPDF_CloseDocument(docHandle);
    return { errorCode: -1, errorCodeStr: 'Failed to generate page content' };
  }

  // Close the page (transfers ownership to document)
  Pdfium.wasmExports.FPDF_ClosePage(pageHandle);

  // Load and return the document
  return _loadDocument(docHandle, false, () => {});
}

/**
 * Set pixel data for an image object
 * @param {number} pageHandle Page handle
 * @param {number} imageObj Image object handle
 * @param {ArrayBuffer} pixels BGRA8888 pixel data
 * @param {number} pixelWidth Image width in pixels
 * @param {number} pixelHeight Image height in pixels
 * @returns {PdfDocument|PdfError}
 */
function _setImageObjPixels(pageHandle, imageObj, pixels, pixelWidth, pixelHeight) {
  const pixelDataPtr = Pdfium.wasmExports.malloc(pixels.byteLength);
  if (!pixelDataPtr) throw new Error('Failed to allocate memory for image pixels');
  new Uint8Array(Pdfium.memory.buffer, pixelDataPtr, pixels.byteLength).set(new Uint8Array(pixels));
  const FPDFBitmap_BGRA = 4;
  const bitmapHandle = Pdfium.wasmExports.FPDFBitmap_CreateEx(
    pixelWidth,
    pixelHeight,
    FPDFBitmap_BGRA,
    pixelDataPtr,
    pixelWidth * 4
  );
  if (!bitmapHandle) {
    Pdfium.wasmExports.free(pixelDataPtr);
    throw new Error('Failed to create bitmap for image object');
  }
  const pageArrayPtr = Pdfium.wasmExports.malloc(4); // Allocate space for one pointer
  new Int32Array(Pdfium.memory.buffer, pageArrayPtr, 1)[0] = pageHandle;
  const result = Pdfium.wasmExports.FPDFImageObj_SetBitmap(pageArrayPtr, 1, imageObj, bitmapHandle);
  Pdfium.wasmExports.free(pageArrayPtr);
  Pdfium.wasmExports.free(pixelDataPtr);
  Pdfium.wasmExports.FPDFBitmap_Destroy(bitmapHandle);
  if (!result) {
    throw new Error('Failed to set bitmap for image object');
  }
}

/**
 * Functions that can be called from the main thread
 */
const functions = {
  loadDocumentFromUrl,
  loadDocumentFromData,
  registerDocumentData,
  loadDocumentFromRegisteredData,
  releaseDocumentData,
  createNewDocument,
  createDocumentFromJpegData,
  loadPagesProgressively,
  reloadPages,
  closeDocument,
  loadOutline,
  loadPage,
  closePage,
  renderPage,
  cancelRender,
  loadText,
  loadStructTree,
  loadLinks,
  loadAnnotations,
  addAnnotation,
  updateAnnotation,
  replaceAnnotation,
  removeAnnotation,
  loadFormFields,
  updateFormField,
  activateFormButton,
  listPageImages,
  decodePageImage,
  reloadFonts,
  addFontData,
  clearAllFontData,
  assemble,
  encodePdf,
};

/**
 * Send a callback invocation message back to the client
 * @param {number} callbackId The callback ID to invoke
 * @param {*} args Arguments to pass to the callback
 */
function invokeCallback(callbackId, ...args) {
  if (callbackId) {
    postMessage({
      type: 'callback',
      callbackId: callbackId,
      args: args,
    });
  }
}

function handleRequest(data) {
  const { id, command, parameters = {} } = data;

  try {
    const result = functions[command](parameters);
    if (result instanceof Promise) {
      result
        .then((finalResult) => {
          if (finalResult.result != null && finalResult.transfer != null) {
            postMessage({ id, status: 'success', result: finalResult.result }, finalResult.transfer);
          } else {
            postMessage({ id, status: 'success', result: finalResult });
          }
        })
        .catch((err) => {
          postMessage({
            id,
            status: 'error',
            error: _error(err),
          });
        });
    } else {
      if (result.result != null && result.transfer != null) {
        postMessage({ id, status: 'success', result: result.result }, result.transfer);
      } else {
        postMessage({ id, status: 'success', result: result });
      }
    }
  } catch (err) {
    postMessage({
      id,
      status: 'error',
      error: _error(err),
    });
  }
}

let messagesBeforeInitialized = [];
let pdfiumInitialized = false;

console.log(`PDFium worker initialized: ${self.location.href}`);

/**
 * Initialize PDFium with optional authentication parameters
 * @param {Object} params - Initialization parameters
 * @param {boolean} params.withCredentials - Whether to include credentials in the fetch
 * @param {Object} params.headers - Additional headers for the fetch request
 */
async function initializePdfium(params = {}) {
  try {
    if (pdfiumInitialized) {
      // Hot-restart or such may call this multiple times, so we can skip re-initialization
      return;
    }

    console.log(`Loading PDFium WASM module from ${pdfiumWasmUrl}`);

    const fetchOptions = {
      credentials: params.withCredentials ? 'include' : 'same-origin',
    };

    if (params.headers) {
      fetchOptions.headers = params.headers;
    }

    let result;
    try {
      result = await WebAssembly.instantiateStreaming(fetch(pdfiumWasmUrl, fetchOptions), {
        env: emEnv,
        wasi_snapshot_preview1: wasi,
      });
    } catch (e) {
      // Fallback for browsers that do not support instantiateStreaming
      console.warn(
        '%cWebAssembly.instantiateStreaming failed, falling back to ArrayBuffer instantiation. Consider to configure your server to serve wasm files as application/wasm',
        'background: red; color: white',
        e
      );
      const response = await fetch(pdfiumWasmUrl, fetchOptions);
      const buffer = await response.arrayBuffer();
      result = await WebAssembly.instantiate(buffer, {
        env: emEnv,
        wasi_snapshot_preview1: wasi,
      });
    }

    Pdfium.initWith(result.instance.exports);
    Pdfium.wasmExports.FPDF_InitLibrary();
    await _installFontMapper();

    pdfiumInitialized = true;

    postMessage({ type: 'ready' });

    // Process queued messages
    messagesBeforeInitialized.forEach((event) => handleRequest(event.data));
    messagesBeforeInitialized = null;
  } catch (err) {
    console.error('Failed to load WASM module:', err);
    postMessage({ type: 'error', error: _error(err) });
    throw err;
  }
}

onmessage = function (e) {
  const data = e.data;

  // Handle init command
  if (data && data.command === 'init') {
    initializePdfium(data.parameters || {})
      .then(() => {
        postMessage({ id: data.id, status: 'success', result: {} });
      })
      .catch((err) => {
        postMessage({ id: data.id, status: 'error', error: _error(err) });
      });
    return;
  }

  if (data && data.id && data.command) {
    if (!pdfiumInitialized && messagesBeforeInitialized) {
      messagesBeforeInitialized.push(e);
      return;
    }
    handleRequest(data);
  } else {
    console.error('Received improperly formatted message:', data);
  }
};

const _errorMappings = {
  0: 'FPDF_ERR_SUCCESS',
  1: 'FPDF_ERR_UNKNOWN',
  2: 'FPDF_ERR_FILE',
  3: 'FPDF_ERR_FORMAT',
  4: 'FPDF_ERR_PASSWORD',
  5: 'FPDF_ERR_SECURITY',
  6: 'FPDF_ERR_PAGE',
  7: 'FPDF_ERR_XFALOAD',
  8: 'FPDF_ERR_XFALAYOUT',
};

function _getErrorMessage(errorCode) {
  const error = _errorMappings[errorCode];
  return error ? `${error} (${errorCode})` : `Unknown error (${errorCode})`;
}

/**
 * String utilities
 */
class StringUtils {
  /**
   * UTF-16 string to bytes
   * @param {number[]} buffer
   * @returns {string} Converted string
   */
  static utf16BytesToString(buffer) {
    let endPtr = 0;
    while (buffer[endPtr] || buffer[endPtr + 1]) endPtr += 2;
    const str = new TextDecoder('utf-16le').decode(new Uint8Array(buffer.buffer, buffer.byteOffset, endPtr));
    return str;
  }
  /**
   * UTF-8 bytes to string
   * @param {number[]} buffer
   * @returns {string} Converted string
   */
  static utf8BytesToString(buffer) {
    let endPtr = 0;
    while (buffer[endPtr] && !(endPtr >= buffer.length)) ++endPtr;

    let str = '';
    let idx = 0;
    while (idx < endPtr) {
      let u0 = buffer[idx++];
      if (!(u0 & 0x80)) {
        str += String.fromCharCode(u0);
        continue;
      }
      const u1 = buffer[idx++] & 63;
      if ((u0 & 0xe0) == 0xc0) {
        str += String.fromCharCode(((u0 & 31) << 6) | u1);
        continue;
      }
      const u2 = buffer[idx++] & 63;
      if ((u0 & 0xf0) == 0xe0) {
        u0 = ((u0 & 15) << 12) | (u1 << 6) | u2;
      } else {
        u0 = ((u0 & 7) << 18) | (u1 << 12) | (u2 << 6) | (buffer[idx++] & 63);
      }
      if (u0 < 0x10000) {
        str += String.fromCharCode(u0);
      } else {
        const ch = u0 - 0x10000;
        str += String.fromCharCode(0xd800 | (ch >> 10), 0xdc00 | (ch & 0x3ff));
      }
    }
    return str;
  }
  /**
   * String to UTF-8 bytes
   * @param {string} str
   * @param {number[]} buffer
   * @returns {number} Number of bytes written to the buffer
   */
  static stringToUtf8Bytes(str, buffer) {
    let idx = 0;
    for (let i = 0; i < str.length; ++i) {
      let u = str.charCodeAt(i);
      if (u >= 0xd800 && u <= 0xdfff) {
        const u1 = str.charCodeAt(++i);
        u = (0x10000 + ((u & 0x3ff) << 10)) | (u1 & 0x3ff);
      }
      if (u <= 0x7f) {
        buffer[idx++] = u;
      } else if (u <= 0x7ff) {
        buffer[idx++] = 0xc0 | (u >> 6);
        buffer[idx++] = 0x80 | (u & 63);
      } else if (u <= 0xffff) {
        buffer[idx++] = 0xe0 | (u >> 12);
        buffer[idx++] = 0x80 | ((u >> 6) & 63);
        buffer[idx++] = 0x80 | (u & 63);
      } else {
        buffer[idx++] = 0xf0 | (u >> 18);
        buffer[idx++] = 0x80 | ((u >> 12) & 63);
        buffer[idx++] = 0x80 | ((u >> 6) & 63);
        buffer[idx++] = 0x80 | (u & 63);
      }
    }
    buffer[idx++] = 0;
    return idx;
  }
  /**
   * Calculate length of UTF-8 string in bytes (it does not contain the terminating '\0' character)
   * @param {string} str String to calculate length
   * @returns {number} Number of bytes
   */
  static lengthBytesUTF8(str) {
    let len = 0;
    for (let i = 0; i < str.length; ++i) {
      let u = str.charCodeAt(i);
      if (u >= 0xd800 && u <= 0xdfff) {
        u = (0x10000 + ((u & 0x3ff) << 10)) | (str.charCodeAt(++i) & 0x3ff);
      }
      if (u <= 0x7f) len += 1;
      else if (u <= 0x7ff) len += 2;
      else if (u <= 0xffff) len += 3;
      else len += 4;
    }
    return len;
  }
  /**
   * Allocate memory for UTF-8 string
   * @param {string} str
   * @returns {number} Pointer to allocated buffer that contains UTF-8 string. The buffer should be released by calling [freeUTF8].
   */
  static allocateUTF8(str) {
    if (str == null) return 0;
    const size = this.lengthBytesUTF8(str) + 1;
    const ptr = Pdfium.wasmExports.malloc(size);
    this.stringToUtf8Bytes(str, new Uint8Array(Pdfium.memory.buffer, ptr, size));
    return ptr;
  }
  /**
   * Release memory allocated for UTF-8 string
   * @param {number} ptr Pointer to allocated buffer
   */
  static freeUTF8(ptr) {
    Pdfium.wasmExports.free(ptr);
  }
  /**
   * Allocate memory for a null-terminated UTF-16LE string
   * @param {string} str
   * @returns {number} Pointer to allocated buffer. Release with [freeUTF16].
   */
  static allocateUTF16(str) {
    if (str == null) return 0;
    const ptr = Pdfium.wasmExports.malloc((str.length + 1) * 2);
    const view = new Uint16Array(Pdfium.memory.buffer, ptr, str.length + 1);
    for (let i = 0; i < str.length; i++) {
      view[i] = str.charCodeAt(i);
    }
    view[str.length] = 0;
    return ptr;
  }
  /**
   * Release memory allocated for UTF-16LE string
   * @param {number} ptr Pointer to allocated buffer
   */
  static freeUTF16(ptr) {
    if (ptr) Pdfium.wasmExports.free(ptr);
  }
}
