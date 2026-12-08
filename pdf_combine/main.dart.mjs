// Compiles a dart2wasm-generated main module from `source` which can then
// be instantiated via the `instantiate` method.
//
// `source` needs to be a `Response` object (or promise thereof) e.g. created
// via the `fetch()` JS API.
export async function compileStreaming(source) {
  const builtins = {builtins: ['js-string'], importedStringConstants: ''};
  return new CompiledApp(
      await _compileStreaming(source, builtins), builtins);
}

// Compiles a dart2wasm-generated wasm module from `bytes` which is then
// instantiable via the `instantiate` method.
export async function compile(bytes) {
  const builtins = {builtins: ['js-string'], importedStringConstants: ''};
  return new CompiledApp(await WebAssembly.compile(bytes, builtins), builtins);
}

let _isCompileStreamingSupported;
async function _compileStreaming(source, builtins) {
  _isCompileStreamingSupported ??= WebAssembly.compileStreaming(
    new Response(
      new Uint8Array([0,97,115,109,1,0,0,0,1,4,1,96,0,0,2,23,1,14,119,97,115,109,58,106,115,45,115,116,114,105,110,103,4,99,97,115,116,0,0]),
      {headers: {'Content-Type': 'application/wasm'}},
    ),
    builtins,
  ).then(() => false, (e) => e instanceof WebAssembly.CompileError);
  if (await _isCompileStreamingSupported) {
    return WebAssembly.compileStreaming(source, builtins);
  }
  return WebAssembly.compile(await (await source).arrayBuffer(), builtins);
}

class CompiledApp {
  constructor(module, builtins) {
    this.module = module;
    this.builtins = builtins;
  }

  // The second argument is an options object containing:
  // `loadDeferredModules` is a JS function that takes an array of module names
  //   matching wasm files produced by the dart2wasm compiler. It also takes a
  //   callback that should be invoked for each loaded module with 2 arguments:
  //   (1) the module name, (2) the loaded module in a format supported by
  //   `WebAssembly.compile` or `WebAssembly.compileStreaming`. The callback
  //   returns a Promise that resolves when the module is instantiated.
  //   loadDeferredModules should return a Promise that resolves when all the
  //   modules have been loaded and the callback promises have resolved.
  // `loadDeferredId` is a JS function that takes load ID produced by the
  //   compiler when the `use-load-ids` option is passed. Each load ID maps to
  //   one or more wasm files as specified in the emitted JSON file. It also
  //   takes a callback that should be invoked for each loaded module with 2
  //   arguments: (1) the module name, (2) the loaded module in a format
  //   supported by `WebAssembly.compile` or `WebAssembly.compileStreaming`.
  //   The callback returns a Promise that resolves when the module is
  //   instantiated.
  //   loadDeferredId should return a Promise that resolves when all the
  //   modules have been loaded and the callback promises have resolved.
  async instantiate(additionalImports, {loadDeferredModules, loadDeferredId} = {}) {
    let dartInstance;

    // Prints to the console
    function printToConsole(value) {
      if (typeof dartPrint == "function") {
        dartPrint(value);
        return;
      }
      if (typeof console == "object" && typeof console.log != "undefined") {
        console.log(value);
        return;
      }
      if (typeof print == "function") {
        print(value);
        return;
      }

      throw "Unable to print message: " + value;
    }

    // A special symbol attached to functions that wrap Dart functions.
    const jsWrappedDartFunctionSymbol = Symbol("JSWrappedDartFunction");

    function finalizeWrapper(dartFunction, wrapped) {
      wrapped.dartFunction = dartFunction;
      wrapped[jsWrappedDartFunctionSymbol] = true;
      return wrapped;
    }

    // Imports
    const dart2wasm = {
            AB: x0 => new Int16Array(x0),
      AC: (o, start, length) => new Uint8ClampedArray(o.buffer, o.byteOffset + start, length),
      AD: x0 => x0.clientX,
      AE: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      AF: s => s.trimLeft(),
      AG: x0 => x0.first(),
      AH: x0 => x0.minWidth,
      AI: () => globalThis.WeakRef,
      AJ: x0 => x0.displayHeight,
      AK: (x0,x1) => { x0.href = x1 },
      AL: x0 => x0.repeat,
      AM: x0 => x0.assetBase,
      B: s => printToConsole(s),
      BB: x0 => new Uint16Array(x0),
      BC: (o, start, length) => new Uint8Array(o.buffer, o.byteOffset + start, length),
      BD: (x0,x1,x2) => x0.addEventListener(x1,x2),
      BE: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      BF: s => s.toUpperCase(),
      BG: x0 => x0.next(),
      BH: (x0,x1) => x0.removeProperty(x1),
      BI: (a, i) => a.splice(i, 1),
      BJ: x0 => x0.displayWidth,
      BK: (x0,x1) => x0.createElement(x1),
      BL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      BM: x0 => x0.loader,
      C: Function.prototype.call.bind(Number.prototype.toString),
      CB: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const getValue = dartInstance.exports.$wasmI16ArrayGet;
        for (let i = 0; i < length; i++) {
          jsArray[jsArrayOffset + i] = getValue(wasmArray, wasmArrayOffset + i);
        }
      },
      CC: (o, start, length) => new Int8Array(o.buffer, o.byteOffset + start, length),
      CD: (x0,x1,x2) => x0.setAttribute(x1,x2),
      CE: (p, s, f) => p.then(s, (e) => f(e, e === undefined)),
      CF: (x0,x1) => x0[x1],
      CG: x0 => x0.current(),
      CH: (x0,x1) => x0.add(x1),
      CI: a => a.pop(),
      CJ: x0 => x0.duration,
      CK: o => o.byteLength,
      CL: x0 => x0.userAgent,
      CM: () => globalThis._flutter,
      D: Function.prototype.call.bind(BigInt.prototype.toString),
      DB: x0 => new Int32Array(x0),
      DC: (x0,x1) => x0.querySelector(x1),
      DD: (x0,x1) => x0.closest(x1),
      DE: (o, i) => o[i],
      DF: x0 => x0.length,
      DG: (x0,x1) => new Intl.v8BreakIterator(x0,x1),
      DH: x0 => x0.data,
      DI: (a, l) => a.length = l,
      DJ: (x0,x1) => ({frameIndex: x0,completeFramesOnly: x1}),
      DK: (x0,x1,x2) => x0.insertBefore(x1,x2),
      DL: (x0,x1,x2,x3) => x0.open(x1,x2,x3),
      E: (exn) => {
        let stackString = exn.toString();
        let frames = stackString.split('\n');
        let drop = 4;
        if (frames[0].startsWith('Error')) {
            drop += 1;
        }
        return frames.slice(drop).join('\n');
      },
      EB: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const getValue = dartInstance.exports.$wasmI32ArrayGet;
        for (let i = 0; i < length; i++) {
          jsArray[jsArrayOffset + i] = getValue(wasmArray, wasmArrayOffset + i);
        }
      },
      EC: (x0,x1) => x0.item(x1),
      ED: (ms, c) =>
      setTimeout(() => dartInstance.exports.$invokeCallback(c),ms),
      EE: o => o.length,
      EF: (x0,x1) => x0.exec(x1),
      EG: x0 => x0.v8BreakIterator,
      EH: (x0,x1) => x0.removeAttribute(x1),
      EI: (x0,x1,x2,x3) => x0.sendCommand(x1,x2,x3),
      EJ: (x0,x1) => x0.decode(x1),
      EK: x0 => x0.id,
      EL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      F: () => new Error().stack,
      FB: x0 => new Uint32Array(x0),
      FC: x0 => x0.length,
      FD: (handle) => clearTimeout(handle),
      FE: o => {
        if (o === undefined) return 1;
        var type = typeof o;
        if (type === 'boolean') return 2;
        if (type === 'number') return 3;
        if (type === 'string') return 4;
        if (o instanceof Array) return 5;
        if (ArrayBuffer.isView(o)) {
          if (o instanceof Int8Array) return 6;
          if (o instanceof Uint8Array) return 7;
          if (o instanceof Uint8ClampedArray) return 8;
          if (o instanceof Int16Array) return 9;
          if (o instanceof Uint16Array) return 10;
          if (o instanceof Int32Array) return 11;
          if (o instanceof Uint32Array) return 12;
          if (o instanceof Float32Array) return 13;
          if (o instanceof Float64Array) return 14;
          if (o instanceof DataView) return 15;
        }
        if (o instanceof ArrayBuffer) return 16;
        // Feature check for `SharedArrayBuffer` before doing a type-check.
        if (globalThis.SharedArrayBuffer !== undefined &&
            o instanceof SharedArrayBuffer) {
            return 17;
        }
        if (o instanceof Promise) return 18;
        return 19;
      },
      FF: x0 => x0.unicode,
      FG: () => globalThis.Intl,
      FH: (x0,x1) => { x0.value = x1 },
      FI: () => globalThis.PdfiumWasmCommunicator,
      FJ: x0 => x0.image,
      FK: x0 => x0.offsetHeight,
      FL: x0 => x0.message,
      G: s => JSON.stringify(s),
      GB: x0 => new Float32Array(x0),
      GC: (x0,x1) => x0.querySelectorAll(x1),
      GD: x0 => x0.maxTouchPoints,
      GE: x0 => x0.language,
      GF: x0 => x0.index,
      GG: (x0,x1) => x0.segment(x1),
      GH: (x0,x1) => { x0.value = x1 },
      GI: (o, offsetInBytes, lengthInBytes) => {
        var dst = new ArrayBuffer(lengthInBytes);
        new Uint8Array(dst).set(new Uint8Array(o, offsetInBytes, lengthInBytes));
        return new DataView(dst);
      },
      GJ: x0 => x0.close(),
      GK: x0 => x0.offsetWidth,
      GL: x0 => x0.lastModified,
      H: Function.prototype.call.bind(Number.prototype.toString),
      HB: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const getValue = dartInstance.exports.$wasmF32ArrayGet;
        for (let i = 0; i < length; i++) {
          jsArray[jsArrayOffset + i] = getValue(wasmArray, wasmArrayOffset + i);
        }
      },
      HC: (x0,x1) => x0.getAttribute(x1),
      HD: x0 => x0.platform,
      HE: (x0,x1,x2,x3) => x0.register(x1,x2,x3),
      HF: (x0,x1) => { x0.lastIndex = x1 },
      HG: x0 => x0.index,
      HH: x0 => x0.value,
      HI: (a, s, e) => a.slice(s, e),
      HJ: (x0,x1,x2,x3,x4) => ({type: x0,data: x1,premultiplyAlpha: x2,colorSpaceConversion: x3,preferAnimation: x4}),
      HK: x0 => x0.stopPropagation(),
      HL: x0 => x0.size,
      I: Function.prototype.call.bind(String.prototype.indexOf),
      IB: x0 => new Float64Array(x0),
      IC: x0 => x0.remove(),
      ID: s => new Date(s * 1000).getTimezoneOffset() * 60,
      IE: () => globalThis.window.FinalizationRegistry,
      IF: x0 => x0.dotAll,
      IG: x0 => x0.next(),
      IH: x0 => x0.selectionDirection,
      II: x0 => new Blob(x0),
      IJ: x0 => new window.ImageDecoder(x0),
      IK: x0 => x0.disabled,
      IL: x0 => x0.name,
      J: (s, p, i) => s.lastIndexOf(p, i),
      JB: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const getValue = dartInstance.exports.$wasmF64ArrayGet;
        for (let i = 0; i < length; i++) {
          jsArray[jsArrayOffset + i] = getValue(wasmArray, wasmArrayOffset + i);
        }
      },
      JC: (x0,x1) => x0.appendChild(x1),
      JD: Date.now,
      JE: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      JF: x0 => x0.ignoreCase,
      JG: x0 => x0.value,
      JH: x0 => x0.selectionStart,
      JI: (x0,x1) => x0.createImageBitmap(x1),
      JJ: x0 => x0.name,
      JK: (x0,x1) => { x0.min = x1 },
      JL: x0 => x0.type,
      K: (exn) => {
        if (exn instanceof Error) {
          return exn.stack;
        } else {
          return null;
        }
      },
      KB: x0 => new ArrayBuffer(x0),
      KC: (x0,x1) => x0.append(x1),
      KD: (x0,x1) => x0.contains(x1),
      KE: x0 => new window.FinalizationRegistry(x0),
      KF: x0 => x0.multiline,
      KG: x0 => x0.done,
      KH: x0 => x0.selectionEnd,
      KI: (x0,x1) => new OffscreenCanvas(x0,x1),
      KJ: x0 => x0.repetitionCount,
      KK: (x0,x1) => { x0.max = x1 },
      KL: (x0,x1) => x0.item(x1),
      L: o => o === undefined,
      LB: (x0,x1,x2) => new Uint8Array(x0,x1,x2),
      LC: (x0,x1,x2,x3) => x0.setProperty(x1,x2,x3),
      LD: (decoder, codeUnits) => decoder.decode(codeUnits),
      LE: (x0,x1) => x0.unregister(x1),
      LF: x0 => x0.flags,
      LG: (o, m, a) => o[m].apply(o, a),
      LH: x0 => x0.value,
      LI: (x0,x1) => x0.getContext(x1),
      LJ: x0 => x0.frameCount,
      LK: (x0,x1) => { x0.disabled = x1 },
      LL: x0 => x0.length,
      M: o => String(o),
      MB: (x0,x1,x2) => new DataView(x0,x1,x2),
      MC: x0 => x0.style,
      MD: () => new TextDecoder("utf-8", {fatal: true}),
      ME: x0 => x0.preventDefault(),
      MF: (s, m) => {
        try {
          return new RegExp(s, m);
        } catch (e) {
          return String(e);
        }
      },
      MG: x0 => x0.iterator,
      MH: x0 => x0.selectionDirection,
      MI: (x0,x1,x2,x3,x4,x5) => x0.drawImage(x1,x2,x3,x4,x5),
      MJ: x0 => x0.selectedTrack,
      MK: (x0,x1) => { x0.scrollLeft = x1 },
      ML: x0 => x0.files,
      N: (c) =>
      queueMicrotask(() => dartInstance.exports.$invokeCallback(c)),
      NB: (o, p) => o[p],
      NC: x0 => x0.debugShowSemanticsNodes,
      ND: () => new TextDecoder("utf-8", {fatal: false}),
      NE: x0 => x0.parent,
      NF: o => o instanceof RegExp,
      NG: () => globalThis.Symbol,
      NH: x0 => x0.selectionStart,
      NI: () => ({}),
      NJ: x0 => x0.completed,
      NK: (x0,x1) => { x0.spellcheck = x1 },
      NL: (x0,x1) => { x0.multiple = x1 },
      O: (x0,x1) => x0.didCreateEngineInitializer(x1),
      OB: (o) => new DataView(o.buffer, o.byteOffset, o.byteLength),
      OC: o => o,
      OD: (a, i, v) => a[i] = v,
      OE: x0 => x0.timeStamp,
      OF: (a, s) => a.join(s),
      OG: (x0,x1) => new Intl.Segmenter(x0,x1),
      OH: x0 => x0.selectionEnd,
      OI: (x0,x1) => x0.convertToBlob(x1),
      OJ: x0 => x0.ready,
      OK: (x0,x1) => { x0.disabled = x1 },
      OL: (x0,x1) => { x0.accept = x1 },
      P: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      PB: Function.prototype.call.bind(Object.getOwnPropertyDescriptor(DataView.prototype, 'byteLength').get),
      PC: o => {
        if (o === undefined || o === null) return 0;
        if (typeof o === 'boolean') return 1;
        return 2;
      },
      PD: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmI8ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      PE: (x0,x1) => x0.hasAttribute(x1),
      PF: (x0,x1) => x0.error(x1),
      PG: x0 => x0.Segmenter,
      PH: (x0,x1) => { x0.name = x1 },
      PI: x0 => x0.arrayBuffer(),
      PJ: x0 => x0.tracks,
      PK: (x0,x1,x2,x3,x4,x5,x6,x7,x8,x9) => x0.drawImage(x1,x2,x3,x4,x5,x6,x7,x8,x9),
      PL: (x0,x1) => { x0.type = x1 },
      Q: (wasmFunction,f) => finalizeWrapper(f, function() { return wasmFunction(f,arguments.length) }),
      QB: o => o.byteOffset,
      QC: (x0,x1) => x0.warn(x1),
      QD: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmI16ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      QE: x0 => x0.type,
      QF: () => globalThis.console,
      QG: x0 => x0.buffer,
      QH: (x0,x1) => { x0.placeholder = x1 },
      QI: (x0,x1) => { x0.quality = x1 },
      QJ: () => globalThis.window.ImageDecoder,
      QK: (x0,x1) => x0.getContext(x1),
      QL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      R: (x0,x1) => ({initializeEngine: x0,autoStart: x1}),
      RB: o => o.buffer,
      RC: x0 => x0.console,
      RD: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmI32ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      RE: (x0,x1) => x0.getModifierState(x1),
      RF: s => s.trimRight(),
      RG: x0 => x0.wasmMemory,
      RH: (x0,x1) => { x0.autocomplete = x1 },
      RI: (x0,x1) => { x0.type = x1 },
      RJ: (x0,x1) => x0.writeText(x1),
      RK: (x0,x1) => { x0.height = x1 },
      RL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      S: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      SB: Function.prototype.call.bind(DataView.prototype.getUint8),
      SC: () => globalThis.window,
      SD: (s) => +s,
      SE: x0 => x0.buttons,
      SF: x0 => x0.blur(),
      SG: () => globalThis.window._flutter_skwasmInstance,
      SH: (x0,x1) => { x0.type = x1 },
      SI: x0 => x0.height,
      SJ: x0 => x0.clipboard,
      SK: (x0,x1) => { x0.width = x1 },
      SL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      T: x0 => new Promise(x0),
      TB: (b, o) => new DataView(b, o),
      TC: (o, c) => o instanceof c,
      TD: s => {
        if (!/^\s*[+-]?(?:Infinity|NaN|(?:\.\d+|\d+(?:\.\d*)?)(?:[eE][+-]?\d+)?)\s*$/.test(s)) {
          return NaN;
        }
        return parseFloat(s);
      },
      TE: x0 => x0.ctrlKey,
      TF: x0 => x0.button,
      TG: () => new TextDecoder(),
      TH: (x0,x1) => { x0.name = x1 },
      TI: x0 => x0.width,
      TJ: (x0,x1) => x0.createElement(x1),
      TK: (x0,x1) => x0.transferFromImageBitmap(x1),
      TL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      U: (x0,x1,x2) => x0.call(x1,x2),
      UB: (b, o, l) => new DataView(b, o, l),
      UC: (string, token) => string.split(token),
      UD: s => s.trim(),
      UE: x0 => x0.getBoundingClientRect(),
      UF: (x0,x1) => x0.prepend(x1),
      UG: (map, o, v) => map.set(o, v),
      UH: (x0,x1) => { x0.placeholder = x1 },
      UI: () => globalThis.window,
      UJ: (x0,x1) => x0.append(x1),
      UK: x0 => x0.rasterEndMilliseconds,
      UL: (x0,x1) => { x0.ondragleave = x1 },
      V: (constructor, args) => {
        const factoryFunction = constructor.bind.apply(
            constructor, [null, ...args]);
        return new factoryFunction();
      },
      VB: Function.prototype.call.bind(DataView.prototype.getFloat64),
      VC: o => o instanceof Array,
      VD: x0 => x0.classList,
      VE: x0 => x0.y,
      VF: x0 => x0.parentElement,
      VG: (map, o) => map.get(o),
      VH: (x0,x1) => { x0.scrollTop = x1 },
      VI: () => new FileReader(),
      VJ: (x0,x1,x2) => x0.insertRule(x1,x2),
      VK: x0 => x0.rasterStartMilliseconds,
      VL: x0 => x0.clientY,
      W: x0 => new Array(x0),
      WB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Float64Array) return 1;
        return 2;
      },
      WC: (a, i) => a[i],
      WD: x0 => x0.relatedTarget,
      WE: x0 => x0.x,
      WF: x0 => x0.innerHeight,
      WG: () => new WeakMap(),
      WH: (x0,x1,x2) => x0.setSelectionRange(x1,x2),
      WI: (x0,x1) => x0.readAsArrayBuffer(x1),
      WJ: (x0,x1) => x0.add(x1),
      WK: x0 => x0.imageBitmaps,
      WL: x0 => x0.clientX,
      X: o => [o],
      XB: Function.prototype.call.bind(DataView.prototype.setFloat64),
      XC: a => a.length,
      XD: x0 => x0.hasFocus(),
      XE: x0 => x0.top,
      XF: x0 => x0.innerWidth,
      XG: x0 => x0.debugSkipFontRetryDelay,
      XH: (x0,x1,x2) => x0.setSelectionRange(x1,x2),
      XI: x0 => x0.result,
      XJ: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      XK: x0 => x0.canvasKitMaximumSurfaces,
      XL: (x0,x1) => { x0.ondragover = x1 },
      Y: (o0, o1) => [o0, o1],
      YB: (t, s) => t.set(s),
      YC: (x0,x1) => x0.test(x1),
      YD: x0 => x0.shiftKey,
      YE: x0 => x0.left,
      YF: x0 => x0.height,
      YG: x0 => x0.status,
      YH: s => {
        if (/[[\]{}()*+?.\\^$|]/.test(s)) {
            s = s.replace(/[[\]{}()*+?.\\^$|]/g, '\\$&');
        }
        return s;
      },
      YI: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      YJ: (x0,x1,x2) => x0.addEventListener(x1,x2),
      YK: x0 => x0.nextSibling,
      YL: (x0,x1) => { x0.ondragenter = x1 },
      Z: (o0, o1, o2) => [o0, o1, o2],
      ZB: Function.prototype.call.bind(DataView.prototype.setFloat32),
      ZC: x0 => x0.userAgent,
      ZD: x0 => x0.body,
      ZE: x0 => x0.scrollTop,
      ZF: x0 => x0.width,
      ZG: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmF32ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      ZH: x0 => x0.keyCode,
      ZI: (x0,x1,x2,x3) => x0.addEventListener(x1,x2,x3),
      ZJ: x0 => x0.preventDefault(),
      ZK: (x0,x1) => x0.debug(x1),
      ZL: (x0,x1) => { x0.ondrop = x1 },
      a: (o0, o1, o2, o3) => [o0, o1, o2, o3],
      aB: Function.prototype.call.bind(DataView.prototype.getFloat32),
      aC: x0 => x0.navigator,
      aD: x0 => x0.visibilityState,
      aE: x0 => x0.offsetTop,
      aF: x0 => x0.clientHeight,
      aG: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmF64ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      aH: (x0,x1) => x0.scrollIntoView(x1),
      aI: (x0,x1,x2,x3) => x0.removeEventListener(x1,x2,x3),
      aJ: x0 => x0.createRange(),
      aK: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      aL: x0 => x0.webkitGetAsEntry(),
      b: (x0,x1,x2) => { x0[x1] = x2 },
      bB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Float32Array) return 1;
        return 2;
      },
      bC: Function.prototype.call.bind(String.prototype.toLowerCase),
      bD: (x0,x1,x2) => x0.removeEventListener(x1,x2),
      bE: x0 => x0.scrollLeft,
      bF: x0 => x0.clientWidth,
      bG: (x0,x1,x2) => x0.set(x1,x2),
      bH: x0 => x0.multiViewEnabled,
      bI: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      bJ: (x0,x1) => x0.selectNode(x1),
      bK: (x0,x1,x2) => x0.addEventListener(x1,x2),
      bL: x0 => x0.createReader(),
      c: o => o,
      cB: Function.prototype.call.bind(DataView.prototype.getUint32),
      cC: Object.is,
      cD: (a, l) => a.length = l,
      cE: x0 => x0.offsetLeft,
      cF: x0 => x0.isConnected,
      cG: x0 => x0.arrayBuffer(),
      cH: (x0,x1) => x0.replaceWith(x1),
      cI: () => new XMLHttpRequest(),
      cJ: x0 => x0.getSelection(),
      cK: x0 => x0.preventDefault(),
      cL: () => new Blob(),
      d: (o, p) => o[p],
      dB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Uint32Array) return 1;
        return 2;
      },
      dC: x0 => x0.vendor,
      dD: x0 => x0.disconnect(),
      dE: x0 => x0.offsetParent,
      dF: x0 => x0.head,
      dG: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof ArrayBuffer) return 1;
        if (globalThis.SharedArrayBuffer !== undefined &&
            o instanceof SharedArrayBuffer) {
          return 2;
        }
        return 3;
      },
      dH: (x0,x1) => { x0.className = x1 },
      dI: (x0,x1,x2,x3) => x0.open(x1,x2,x3),
      dJ: x0 => x0.removeAllRanges(),
      dK: (x0,x1) => x0.querySelector(x1),
      dL: (x0,x1,x2,x3) => x0.slice(x1,x2,x3),
      e: () => globalThis,
      eB: Function.prototype.call.bind(DataView.prototype.getInt32),
      eC: (x0,x1) => x0.createTextNode(x1),
      eD: x0 => new Intl.Locale(x0),
      eE: x0 => x0.offsetY,
      eF: (x0,x1) => { x0.content = x1 },
      eG: (x0,x1) => x0.fetch(x1),
      eH: (x0,x1) => { x0.tabIndex = x1 },
      eI: x0 => x0.send(),
      eJ: (x0,x1) => x0.addRange(x1),
      eK: (x0,x1) => x0.appendChild(x1),
      eL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      f: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      fB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Int32Array) return 1;
        return 2;
      },
      fC: (x0,x1) => { x0.id = x1 },
      fD: x0 => x0.region,
      fE: x0 => x0.offsetX,
      fF: (x0,x1) => { x0.name = x1 },
      fG: x0 => x0.fontFallbackBaseUrl,
      fH: (x0,x1) => { x0.action = x1 },
      fI: x0 => x0.type,
      fJ: () => globalThis.window,
      fK: x0 => x0.src,
      fL: (x0,x1) => x0.file(x1),
      g: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      gB: o => o instanceof Uint16Array,
      gC: (x0,x1) => { x0.nonce = x1 },
      gD: x0 => x0.script,
      gE: (o, p, r) => o.replaceAll(p, () => r),
      gF: (x0,x1) => x0.removeChild(x1),
      gG: (handle) => clearInterval(handle),
      gH: (x0,x1) => { x0.method = x1 },
      gI: x0 => x0.response,
      gJ: (x0,x1) => { x0.innerText = x1 },
      gK: (x0,x1) => { x0.src = x1 },
      gL: x0 => x0.fullPath,
      h: (x0,x1) => ({addView: x0,removeView: x1}),
      hB: Function.prototype.call.bind(DataView.prototype.getUint16),
      hC: x0 => x0.nonce,
      hD: x0 => x0.language,
      hE: x0 => x0.deltaMode,
      hF: x0 => x0.firstChild,
      hG: (ms, c) =>
      setInterval(() => dartInstance.exports.$invokeCallback(c), ms),
      hH: (x0,x1) => { x0.noValidate = x1 },
      hI: (x0,x1) => { x0.responseType = x1 },
      hJ: x0 => x0.offsetY,
      hK: x0 => x0.href,
      hL: x0 => x0.name,
      i: (l, r) => l === r,
      iB: o => o instanceof Int16Array,
      iC: () => globalThis.window.flutterConfiguration,
      iD: x0 => x0.languages,
      iE: x0 => x0.deltaY,
      iF: x0 => x0.viewConstraints,
      iG: () => Date.now(),
      iH: x0 => x0.click(),
      iI: x0 => x0.vendor,
      iJ: x0 => x0.offsetX,
      iK: x0 => x0.location,
      iL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      j: x0 => x0.random(),
      jB: Function.prototype.call.bind(DataView.prototype.getInt16),
      jC: (x0,x1) => x0.attachShadow(x1),
      jD: (x0,x1) => x0.observe(x1),
      jE: x0 => x0.deltaX,
      jF: x0 => x0.hostElement,
      jG: (x0,x1,x2,x3) => x0.pushState(x1,x2,x3),
      jH: (x0,x1) => x0.getElementsByClassName(x1),
      jI: x0 => x0.navigator,
      jJ: x0 => x0.button,
      jK: x0 => x0.baseURI,
      jL: (x0,x1) => x0.readEntries(x1),
      k: o => o,
      kB: o => o instanceof Uint8ClampedArray,
      kC: (x0,x1) => x0.createElement(x1),
      kD: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      kE: x0 => x0.wheelDeltaY,
      kF: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      kG: x0 => x0.history,
      kH: (x0,x1) => x0.dispatchEvent(x1),
      kI: x0 => x0.pop(),
      kJ: x0 => x0.classList,
      kK: (x0,x1) => { x0.async = x1 },
      kL: x0 => x0.isDirectory,
      l: o => {
        if (o === undefined || o === null) return 0;
        if (typeof o === 'number') return 1;
        return 2;
      },
      lB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Uint8Array) return 1;
        return 2;
      },
      lC: x0 => x0.scale,
      lD: x0 => new ResizeObserver(x0),
      lE: x0 => x0.wheelDeltaX,
      lF: x0 => ({runApp: x0}),
      lG: x0 => x0.search,
      lH: (x0,x1) => x0.createEvent(x1),
      lI: x0 => ({type: x0}),
      lJ: (x0,x1) => { x0.height = x1 },
      lK: (x0,x1) => { x0.charset = x1 },
      lL: (x0,x1) => x0[x1],
      m: () => globalThis.Math,
      mB: Function.prototype.call.bind(DataView.prototype.setInt32),
      mC: x0 => x0.visualViewport,
      mD: (x0,x1) => x0.getPropertyValue(x1),
      mE: x0 => x0.bottom,
      mF: Function.prototype.call.bind(DataView.prototype.setBigInt64),
      mG: x0 => x0.location,
      mH: (x0,x1,x2,x3) => x0.initEvent(x1,x2,x3),
      mI: (x0,x1) => new Blob(x0,x1),
      mJ: (x0,x1) => { x0.width = x1 },
      mK: (x0,x1) => { x0.type = x1 },
      mL: x0 => x0.length,
      n: (x0,x1,x2,x3) => x0.addEventListener(x1,x2,x3),
      nB: Function.prototype.call.bind(DataView.prototype.setUint32),
      nC: x0 => x0.devicePixelRatio,
      nD: x0 => globalThis.parseFloat(x0),
      nE: x0 => x0.right,
      nF: (o, start, length) => new BigInt64Array(o.buffer, o.byteOffset + start, length),
      nG: x0 => x0.pathname,
      nH: x0 => x0.readText(),
      nI: x0 => globalThis.URL.createObjectURL(x0),
      nJ: x0 => x0.style,
      nK: x0 => { globalThis.pdfiumWasmWorkerUrl = x0 },
      nL: x0 => x0.items,
      o: b => !!b,
      oB: Function.prototype.call.bind(DataView.prototype.setInt16),
      oC: x0 => x0.height,
      oD: (x0,x1) => x0.getComputedStyle(x1),
      oE: x0 => x0.clientY,
      oF: Function.prototype.call.bind(DataView.prototype.getBigInt64),
      oG: (x0,x1,x2,x3) => x0.replaceState(x1,x2,x3),
      oH: x0 => x0.clipboard,
      oI: () => {
        return typeof process != "undefined" &&
               Object.prototype.toString.call(process) == "[object process]" &&
               process.platform == "win32"
      },
      oJ: x0 => x0.sheet,
      oK: x0 => x0.content,
      oL: x0 => x0.dataTransfer,
      p: () => globalThis.document,
      pB: Function.prototype.call.bind(DataView.prototype.setUint16),
      pC: x0 => x0.width,
      pD: x0 => x0.documentElement,
      pE: x0 => x0.clientX,
      pF: () => typeof dartUseDateNowForTicks !== "undefined",
      pG: o => {
        const proto = Object.getPrototypeOf(o);
        return proto === Object.prototype || proto === null;
      },
      pH: (x0,x1) => x0.writeText(x1),
      pI: x0 => x0.close(),
      pJ: x0 => x0.head,
      pK: (x0,x1,x2) => x0.digest(x1,x2),
      pL: x0 => x0.extraAssets,
      q: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      qB: Function.prototype.call.bind(DataView.prototype.setUint8),
      qC: x0 => x0.screen,
      qD: x0 => x0.computedStyleMap(),
      qE: x0 => x0.changedTouches,
      qF: () => Date.now(),
      qG: o => Object.keys(o),
      qH: x0 => x0.unlock(),
      qI: x0 => x0.close(),
      qJ: () => globalThis.document,
      qK: x0 => x0.subtle,
      qL: x0 => x0.fontManifest,
      r: (x0,x1) => x0.focus(x1),
      rB: Function.prototype.call.bind(DataView.prototype.setInt8),
      rC: (string, times) => string.repeat(times),
      rD: (x0,x1) => x0.get(x1),
      rE: x0 => x0.key,
      rF: () => 1000 * performance.now(),
      rG: x0 => x0.state,
      rH: (x0,x1) => x0.lock(x1),
      rI: x0 => x0.height,
      rJ: x0 => x0.allocateRenderId(),
      rK: x0 => x0.crypto,
      rL: x0 => x0.assetManifest,
      s: () => ({}),
      sB: Function.prototype.call.bind(DataView.prototype.getInt8),
      sC: o => {
        if (o === null || o === undefined) return 0;
        if (typeof(o) === 'string') return 1;
        return 2;
      },
      sD: (o, p) => p in o,
      sE: x0 => x0.identifier,
      sF: (x0,x1) => x0.requestAnimationFrame(x1),
      sG: x0 => x0.hash,
      sH: x0 => x0.orientation,
      sI: x0 => x0.width,
      sJ: (o, p) => delete o[p],
      sK: x0 => x0.hostElement,
      sL: x0 => x0.buildConfig,
      t: (o, p, v) => o[p] = v,
      tB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Int8Array) return 1;
        return 2;
      },
      tC: x0 => x0.tabIndex,
      tD: (x0,x1) => { x0.textContent = x1 },
      tE: x0 => x0.touches,
      tF: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      tG: x0 => x0.state,
      tH: (x0,x1) => x0.querySelector(x1),
      tI: (x0,x1,x2,x3,x4,x5) => x0.createImageBitmap(x1,x2,x3,x4,x5),
      tJ: (x0,x1) => x0.append(x1),
      tK: x0 => x0.location,
      tL: x0 => x0.length,
      u: () => [],
      uB: (o, start, length) => new Float64Array(o.buffer, o.byteOffset + start, length),
      uC: (x0,x1) => x0.contains(x1),
      uD: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      uE: x0 => x0.pressure,
      uF: x0 => x0.now(),
      uG: (x0,x1) => x0.go(x1),
      uH: (x0,x1) => { x0.title = x1 },
      uI: (x0,x1) => x0.createImageBitmap(x1),
      uJ: x0 => x0.click(),
      uK: (x0,x1) => x0.getModifierState(x1),
      uL: x0 => x0.getReader(),
      v: (a, i) => a.push(i),
      vB: (o, start, length) => new Float32Array(o.buffer, o.byteOffset + start, length),
      vC: x0 => x0.activeElement,
      vD: x0 => x0.matches,
      vE: x0 => x0.tiltY,
      vF: x0 => x0.performance,
      vG: (x0,x1) => x0.querySelectorAll(x1),
      vH: (x0,x1) => x0.vibrate(x1),
      vI: x0 => new Blob(x0),
      vJ: x0 => globalThis.URL.revokeObjectURL(x0),
      vK: x0 => x0.metaKey,
      vL: x0 => x0.value,
      w: x0 => new Int8Array(x0),
      wB: (o, start, length) => new Uint32Array(o.buffer, o.byteOffset + start, length),
      wC: x0 => x0.parentNode,
      wD: (x0,x1) => x0.matchMedia(x1),
      wE: x0 => x0.tiltX,
      wF: x0 => new Uint8Array(x0),
      wG: (d, digits) => d.toFixed(digits),
      wH: x0 => x0.content,
      wI: x0 => x0.close(),
      wJ: x0 => x0.remove(),
      wK: x0 => x0.altKey,
      wL: x0 => x0.done,
      x: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const getValue = dartInstance.exports.$wasmI8ArrayGet;
        for (let i = 0; i < length; i++) {
          jsArray[jsArrayOffset + i] = getValue(wasmArray, wasmArrayOffset + i);
        }
      },
      xB: (o, start, length) => new Int32Array(o.buffer, o.byteOffset + start, length),
      xC: x0 => x0.tagName,
      xD: x0 => x0.matches,
      xE: x0 => x0.pointerType,
      xF: (x0,x1,x2) => x0.slice(x1,x2),
      xG: x0 => x0.maxHeight,
      xH: x0 => x0.document,
      xI: x0 => x0.naturalHeight,
      xJ: x0 => x0.body,
      xK: x0 => x0.ctrlKey,
      xL: x0 => x0.read(),
      y: x0 => new Uint8Array(x0),
      yB: (o, start, length) => new Uint16Array(o.buffer, o.byteOffset + start, length),
      yC: x0 => x0.target,
      yD: o => typeof o === 'function' && o[jsWrappedDartFunctionSymbol] === true,
      yE: x0 => x0.pointerId,
      yF: (x0,x1) => x0.decode(x1),
      yG: x0 => x0.maxWidth,
      yH: x0 => new WeakRef(x0),
      yI: x0 => x0.naturalWidth,
      yJ: () => globalThis.document,
      yK: x0 => x0.isComposing,
      yL: x0 => x0.body,
      z: x0 => new Uint8ClampedArray(x0),
      zB: (o, start, length) => new Int16Array(o.buffer, o.byteOffset + start, length),
      zC: x0 => x0.clientY,
      zD: f => f.dartFunction,
      zE: x0 => x0.getCoalescedEvents(),
      zF: (x0,x1) => x0.adoptText(x1),
      zG: x0 => x0.minHeight,
      zH: x0 => x0.deref(),
      zI: (x0,x1) => { x0.src = x1 },
      zJ: (x0,x1) => { x0.download = x1 },
      zK: x0 => x0.code,
      zL: (x0,x1) => new OffscreenCanvas(x0,x1),

    };

    const baseImports = {
      _: dart2wasm,
      Math: Math,
      Date: Date,
      Object: Object,
      Array: Array,
      Reflect: Reflect,
      WebAssembly: {
        JSTag: WebAssembly.JSTag,
      },
      "": new Proxy({}, { get(_, prop) { return prop; } }),

    };

    

    dartInstance = await WebAssembly.instantiate(this.module, {
      ...baseImports,
      ...additionalImports,
      
    });

    return new InstantiatedApp(this, dartInstance);
  }
}

class InstantiatedApp {
  constructor(compiledApp, instantiatedModule) {
    this.compiledApp = compiledApp;
    this.instantiatedModule = instantiatedModule;
  }

  // Call the main function with the given arguments.
  invokeMain(...args) {
    this.instantiatedModule.exports.$invokeMain(args);
  }
}
