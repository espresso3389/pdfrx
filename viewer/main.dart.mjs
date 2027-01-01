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
      AD: x0 => x0.screen,
      AE: (x0,x1) => x0.get(x1),
      AF: x0 => x0.changedTouches,
      AG: x0 => x0.current(),
      AH: x0 => x0.value,
      AI: (x0,x1,x2,x3) => x0.sendCommand(x1,x2,x3),
      AJ: (x0,x1) => { x0.height = x1 },
      AK: x0 => new Blob(x0),
      AL: (x0,x1,x2,x3) => x0.open(x1,x2,x3),
      AM: x0 => x0.type,
      B: s => printToConsole(s),
      BB: x0 => new Uint16Array(x0),
      BC: (o, start, length) => new Uint8Array(o.buffer, o.byteOffset + start, length),
      BD: o => {
        if (o === null || o === undefined) return 0;
        if (typeof(o) === 'string') return 1;
        return 2;
      },
      BE: (o, p) => p in o,
      BF: x0 => x0.key,
      BG: (x0,x1) => new Intl.v8BreakIterator(x0,x1),
      BH: x0 => x0.selectionDirection,
      BI: () => globalThis.PdfiumWasmCommunicator,
      BJ: (x0,x1) => { x0.width = x1 },
      BK: x0 => x0.close(),
      BL: x0 => x0.send(),
      BM: (x0,x1) => x0.item(x1),
      C: Function.prototype.call.bind(Number.prototype.toString),
      CB: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const getValue = dartInstance.exports.$wasmI16ArrayGet;
        for (let i = 0; i < length; i++) {
          jsArray[jsArrayOffset + i] = getValue(wasmArray, wasmArrayOffset + i);
        }
      },
      CC: (o, start, length) => new Int8Array(o.buffer, o.byteOffset + start, length),
      CD: x0 => x0.tabIndex,
      CE: (x0,x1) => { x0.textContent = x1 },
      CF: x0 => x0.identifier,
      CG: x0 => x0.v8BreakIterator,
      CH: x0 => x0.selectionStart,
      CI: x0 => new WeakRef(x0),
      CJ: x0 => x0.style,
      CK: (x0,x1) => { x0.src = x1 },
      CL: x0 => x0.type,
      CM: x0 => x0.length,
      D: Function.prototype.call.bind(BigInt.prototype.toString),
      DB: x0 => new Int32Array(x0),
      DC: (x0,x1) => x0.querySelector(x1),
      DD: (x0,x1) => x0.contains(x1),
      DE: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      DF: x0 => x0.touches,
      DG: () => globalThis.Intl,
      DH: x0 => x0.selectionEnd,
      DI: x0 => x0.deref(),
      DJ: x0 => x0.sheet,
      DK: x0 => x0.duration,
      DL: x0 => x0.response,
      DM: x0 => x0.files,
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
      ED: x0 => x0.activeElement,
      EE: x0 => x0.matches,
      EF: x0 => x0.pressure,
      EG: (x0,x1) => x0.segment(x1),
      EH: x0 => x0.value,
      EI: () => globalThis.WeakRef,
      EJ: x0 => x0.head,
      EK: (x0,x1) => ({frameIndex: x0,completeFramesOnly: x1}),
      EL: (x0,x1) => { x0.responseType = x1 },
      EM: (x0,x1) => { x0.multiple = x1 },
      F: () => new Error().stack,
      FB: x0 => new Uint32Array(x0),
      FC: x0 => x0.length,
      FD: x0 => x0.parentNode,
      FE: (x0,x1) => x0.matchMedia(x1),
      FF: x0 => x0.tiltY,
      FG: x0 => x0.index,
      FH: x0 => x0.selectionDirection,
      FI: (a, i) => a.splice(i, 1)[0],
      FJ: () => globalThis.document,
      FK: (x0,x1) => x0.decode(x1),
      FL: x0 => x0.vendor,
      FM: (x0,x1) => { x0.accept = x1 },
      G: s => JSON.stringify(s),
      GB: x0 => new Float32Array(x0),
      GC: (x0,x1) => x0.querySelectorAll(x1),
      GD: x0 => x0.tagName,
      GE: x0 => x0.matches,
      GF: x0 => x0.tiltX,
      GG: x0 => x0.next(),
      GH: x0 => x0.selectionStart,
      GI: (x0,x1,x2) => x0.insertBefore(x1,x2),
      GJ: x0 => x0.nextSibling,
      GK: x0 => x0.image,
      GL: (x0,x1) => x0.item(x1),
      GM: (x0,x1) => { x0.type = x1 },
      H: Function.prototype.call.bind(Number.prototype.toString),
      HB: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const getValue = dartInstance.exports.$wasmF32ArrayGet;
        for (let i = 0; i < length; i++) {
          jsArray[jsArrayOffset + i] = getValue(wasmArray, wasmArrayOffset + i);
        }
      },
      HC: (x0,x1) => x0.getAttribute(x1),
      HD: x0 => x0.target,
      HE: o => typeof o === 'function' && o[jsWrappedDartFunctionSymbol] === true,
      HF: x0 => x0.pointerType,
      HG: x0 => x0.value,
      HH: x0 => x0.selectionEnd,
      HI: x0 => x0.id,
      HJ: (x0,x1) => x0.debug(x1),
      HK: x0 => x0.close(),
      HL: (x0,x1) => x0.removeChild(x1),
      HM: x0 => x0.extraAssets,
      I: Function.prototype.call.bind(String.prototype.indexOf),
      IB: x0 => new Float64Array(x0),
      IC: x0 => x0.remove(),
      ID: x0 => x0.clientY,
      IE: f => f.dartFunction,
      IF: x0 => x0.pointerId,
      IG: x0 => x0.done,
      IH: (x0,x1) => { x0.name = x1 },
      II: x0 => x0.offsetHeight,
      IJ: (x0,x1) => x0.getRandomValues(x1),
      IK: (x0,x1,x2,x3,x4) => ({type: x0,data: x1,premultiplyAlpha: x2,colorSpaceConversion: x3,preferAnimation: x4}),
      IL: x0 => x0.click(),
      IM: x0 => x0.fontManifest,
      J: (s, p, i) => s.lastIndexOf(p, i),
      JB: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const getValue = dartInstance.exports.$wasmF64ArrayGet;
        for (let i = 0; i < length; i++) {
          jsArray[jsArrayOffset + i] = getValue(wasmArray, wasmArrayOffset + i);
        }
      },
      JC: (x0,x1) => x0.appendChild(x1),
      JD: x0 => x0.clientX,
      JE: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      JF: x0 => x0.getCoalescedEvents(),
      JG: (o, m, a) => o[m].apply(o, a),
      JH: (x0,x1) => { x0.placeholder = x1 },
      JI: x0 => x0.offsetWidth,
      JJ: () => globalThis.crypto,
      JK: x0 => new window.ImageDecoder(x0),
      JL: x0 => x0.length,
      JM: x0 => x0.assetManifest,
      K: (exn) => {
        if (exn instanceof Error) {
          return exn.stack;
        } else {
          return null;
        }
      },
      KB: x0 => new ArrayBuffer(x0),
      KC: (x0,x1) => x0.append(x1),
      KD: (x0,x1,x2) => x0.addEventListener(x1,x2),
      KE: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      KF: s => s.trimLeft(),
      KG: x0 => x0.iterator,
      KH: (x0,x1) => { x0.autocomplete = x1 },
      KI: x0 => x0.stopPropagation(),
      KJ: l => new DataView(new ArrayBuffer(l)),
      KK: x0 => x0.name,
      KL: x0 => x0.children,
      KM: x0 => x0.buildConfig,
      L: o => o === undefined,
      LB: (x0,x1,x2) => new Uint8Array(x0,x1,x2),
      LC: (x0,x1,x2,x3) => x0.setProperty(x1,x2,x3),
      LD: (x0,x1,x2) => x0.setAttribute(x1,x2),
      LE: (p, s, f) => p.then(s, (e) => f(e, e === undefined)),
      LF: (x0,x1) => x0[x1],
      LG: () => globalThis.Symbol,
      LH: (x0,x1) => { x0.type = x1 },
      LI: x0 => x0.disabled,
      LJ: (x0,x1) => x0.createElement(x1),
      LK: x0 => x0.repetitionCount,
      LL: (x0,x1) => { x0.download = x1 },
      LM: x0 => x0.length,
      M: o => String(o),
      MB: (x0,x1,x2) => new DataView(x0,x1,x2),
      MC: x0 => x0.style,
      MD: (x0,x1) => x0.closest(x1),
      ME: (o, i) => o[i],
      MF: x0 => x0.index,
      MG: (x0,x1) => new Intl.Segmenter(x0,x1),
      MH: (x0,x1) => { x0.name = x1 },
      MI: (x0,x1) => { x0.min = x1 },
      MJ: (x0,x1) => x0.getContext(x1),
      MK: x0 => x0.frameCount,
      ML: (x0,x1) => { x0.href = x1 },
      MM: x0 => x0.getReader(),
      N: (c) =>
      queueMicrotask(() => dartInstance.exports.$invokeCallback(c)),
      NB: (o, p) => o[p],
      NC: x0 => x0.debugShowSemanticsNodes,
      ND: (ms, c) =>
      setTimeout(() => dartInstance.exports.$invokeCallback(c),ms),
      NE: o => o.length,
      NF: s => s.toUpperCase(),
      NG: x0 => x0.Segmenter,
      NH: (x0,x1) => { x0.placeholder = x1 },
      NI: (x0,x1) => { x0.max = x1 },
      NJ: (x0,x1) => x0.measureText(x1),
      NK: x0 => x0.selectedTrack,
      NL: x0 => x0.body,
      NM: x0 => x0.value,
      O: (x0,x1) => x0.didCreateEngineInitializer(x1),
      OB: (o) => new DataView(o.buffer, o.byteOffset, o.byteLength),
      OC: o => o,
      OD: (handle) => clearTimeout(handle),
      OE: o => {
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
      OF: x0 => x0.flags,
      OG: x0 => x0.buffer,
      OH: (x0,x1) => { x0.scrollTop = x1 },
      OI: (x0,x1) => { x0.disabled = x1 },
      OJ: (x0,x1,x2,x3,x4) => x0.clearRect(x1,x2,x3,x4),
      OK: x0 => x0.completed,
      OL: (x0,x1) => { x0.id = x1 },
      OM: x0 => x0.done,
      P: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      PB: Function.prototype.call.bind(Object.getOwnPropertyDescriptor(DataView.prototype, 'byteLength').get),
      PC: o => {
        if (o === undefined || o === null) return 0;
        if (typeof o === 'boolean') return 1;
        return 2;
      },
      PD: x0 => x0.maxTouchPoints,
      PE: x0 => x0.language,
      PF: (a, s) => a.join(s),
      PG: x0 => x0.wasmMemory,
      PH: (x0,x1,x2) => x0.setSelectionRange(x1,x2),
      PI: (x0,x1) => { x0.scrollLeft = x1 },
      PJ: (x0,x1,x2,x3) => x0.fillText(x1,x2,x3),
      PK: x0 => x0.ready,
      PL: x0 => x0.abort(),
      PM: x0 => x0.read(),
      Q: (wasmFunction,f) => finalizeWrapper(f, function() { return wasmFunction(f,arguments.length) }),
      QB: o => o.byteOffset,
      QC: (x0,x1) => x0.warn(x1),
      QD: x0 => x0.platform,
      QE: (x0,x1,x2,x3) => x0.register(x1,x2,x3),
      QF: (x0,x1) => x0.error(x1),
      QG: () => globalThis.window._flutter_skwasmInstance,
      QH: (x0,x1,x2) => x0.setSelectionRange(x1,x2),
      QI: (x0,x1) => { x0.spellcheck = x1 },
      QJ: (x0,x1,x2,x3,x4) => x0.getImageData(x1,x2,x3,x4),
      QK: x0 => x0.tracks,
      QL: () => new AbortController(),
      QM: x0 => x0.body,
      R: (x0,x1) => ({initializeEngine: x0,autoStart: x1}),
      RB: o => o.buffer,
      RC: x0 => x0.console,
      RD: s => new Date(s * 1000).getTimezoneOffset() * 60,
      RE: () => globalThis.window.FinalizationRegistry,
      RF: () => globalThis.console,
      RG: () => new TextDecoder(),
      RH: s => {
        if (/[[\]{}()*+?.\\^$|]/.test(s)) {
            s = s.replace(/[[\]{}()*+?.\\^$|]/g, '\\$&');
        }
        return s;
      },
      RI: (x0,x1) => { x0.disabled = x1 },
      RJ: (x0,x1,x2,x3) => x0.putImageData(x1,x2,x3),
      RK: () => globalThis.window.ImageDecoder,
      RL: (x0,x1,x2,x3,x4,x5) => ({method: x0,headers: x1,body: x2,credentials: x3,redirect: x4,signal: x5}),
      RM: x0 => x0.assetBase,
      S: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      SB: Function.prototype.call.bind(DataView.prototype.getUint8),
      SC: () => globalThis.window,
      SD: Date.now,
      SE: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      SF: s => s.trimRight(),
      SG: (map, o, v) => map.set(o, v),
      SH: x0 => x0.keyCode,
      SI: (x0,x1,x2,x3) => x0.drawImage(x1,x2,x3),
      SJ: x0 => x0.arrayBuffer(),
      SK: x0 => x0.allocateRenderId(),
      SL: (x0,x1) => globalThis.fetch(x0,x1),
      SM: x0 => x0.loader,
      T: x0 => new Promise(x0),
      TB: (b, o) => new DataView(b, o),
      TC: (o, c) => o instanceof c,
      TD: (x0,x1) => x0.contains(x1),
      TE: x0 => new window.FinalizationRegistry(x0),
      TF: x0 => x0.blur(),
      TG: (map, o) => map.get(o),
      TH: (x0,x1) => x0.scrollIntoView(x1),
      TI: (x0,x1,x2,x3,x4,x5,x6,x7,x8,x9) => x0.drawImage(x1,x2,x3,x4,x5,x6,x7,x8,x9),
      TJ: (x0,x1) => { x0.height = x1 },
      TK: (o, p) => delete o[p],
      TL: (x0,x1) => x0.get(x1),
      TM: () => globalThis._flutter,
      U: (x0,x1,x2) => x0.call(x1,x2),
      UB: (b, o, l) => new DataView(b, o, l),
      UC: (x0,x1) => x0.exec(x1),
      UD: (decoder, codeUnits) => decoder.decode(codeUnits),
      UE: (x0,x1) => x0.unregister(x1),
      UF: x0 => x0.button,
      UG: () => new WeakMap(),
      UH: x0 => x0.multiViewEnabled,
      UI: (x0,x1) => x0.getContext(x1),
      UJ: (x0,x1) => { x0.width = x1 },
      UK: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      UL: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1,x2) { return wasmFunction(f,arguments.length,x0,x1,x2) }),
      V: (constructor, args) => {
        const factoryFunction = constructor.bind.apply(
            constructor, [null, ...args]);
        return new factoryFunction();
      },
      VB: Function.prototype.call.bind(DataView.prototype.getFloat64),
      VC: x0 => x0.length,
      VD: () => new TextDecoder("utf-8", {fatal: true}),
      VE: x0 => x0.preventDefault(),
      VF: (x0,x1) => x0.prepend(x1),
      VG: (d, digits) => d.toFixed(digits),
      VH: (x0,x1) => x0.replaceWith(x1),
      VI: (x0,x1) => { x0.height = x1 },
      VJ: x0 => x0.convertToBlob(),
      VK: (x0,x1,x2) => x0.addEventListener(x1,x2),
      VL: (x0,x1) => x0.forEach(x1),
      W: x0 => new Array(x0),
      WB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Float64Array) return 1;
        return 2;
      },
      WC: (x0,x1) => { x0.lastIndex = x1 },
      WD: () => new TextDecoder("utf-8", {fatal: false}),
      WE: x0 => x0.parent,
      WF: x0 => x0.parentElement,
      WG: x0 => x0.maxHeight,
      WH: (x0,x1) => { x0.className = x1 },
      WI: (x0,x1) => { x0.width = x1 },
      WJ: (x0,x1,x2) => new ImageData(x0,x1,x2),
      WK: x0 => x0.preventDefault(),
      WL: x0 => x0.name,
      X: o => [o],
      XB: Function.prototype.call.bind(DataView.prototype.setFloat64),
      XC: (s, m) => {
        try {
          return new RegExp(s, m);
        } catch (e) {
          return String(e);
        }
      },
      XD: (a, i, v) => a[i] = v,
      XE: x0 => x0.timeStamp,
      XF: x0 => x0.innerHeight,
      XG: x0 => x0.maxWidth,
      XH: (x0,x1) => { x0.tabIndex = x1 },
      XI: (x0,x1) => x0.transferFromImageBitmap(x1),
      XJ: (x0,x1) => x0.getContext(x1),
      XK: () => globalThis.document,
      XL: x0 => x0.statusText,
      Y: (o0, o1) => [o0, o1],
      YB: (t, s) => t.set(s),
      YC: o => o instanceof RegExp,
      YD: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmI8ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      YE: (x0,x1) => x0.hasAttribute(x1),
      YF: x0 => x0.innerWidth,
      YG: x0 => x0.minHeight,
      YH: (x0,x1) => { x0.action = x1 },
      YI: x0 => x0.height,
      YJ: (x0,x1) => new OffscreenCanvas(x0,x1),
      YK: (x0,x1) => x0.createElement(x1),
      YL: x0 => x0.url,
      Z: (o0, o1, o2) => [o0, o1, o2],
      ZB: Function.prototype.call.bind(DataView.prototype.setFloat32),
      ZC: (string, times) => string.repeat(times),
      ZD: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmI16ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      ZE: x0 => x0.type,
      ZF: x0 => x0.height,
      ZG: x0 => x0.minWidth,
      ZH: (x0,x1) => { x0.method = x1 },
      ZI: x0 => x0.width,
      ZJ: x0 => x0.allocationSize(),
      ZK: (x0,x1) => x0.querySelector(x1),
      ZL: x0 => x0.status,
      a: (o0, o1, o2, o3) => [o0, o1, o2, o3],
      aB: Function.prototype.call.bind(DataView.prototype.getFloat32),
      aC: x0 => x0.dotAll,
      aD: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmI32ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      aE: (x0,x1) => x0.getModifierState(x1),
      aF: x0 => x0.width,
      aG: x0 => x0.debugSkipFontRetryDelay,
      aH: (x0,x1) => { x0.noValidate = x1 },
      aI: x0 => x0.rasterEndMilliseconds,
      aJ: (x0,x1) => x0.copyTo(x1),
      aK: (x0,x1) => x0.appendChild(x1),
      aL: x0 => x0.getReader(),
      b: (x0,x1,x2) => { x0[x1] = x2 },
      bB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Float32Array) return 1;
        return 2;
      },
      bC: x0 => x0.unicode,
      bD: (s) => +s,
      bE: x0 => x0.buttons,
      bF: x0 => x0.clientHeight,
      bG: x0 => x0.status,
      bH: x0 => x0.click(),
      bI: x0 => x0.rasterStartMilliseconds,
      bJ: (x0,x1) => x0.toDataURL(x1),
      bK: (x0,x1,x2,x3) => x0.removeEventListener(x1,x2,x3),
      bL: x0 => x0.read(),
      c: o => o,
      cB: Function.prototype.call.bind(DataView.prototype.getUint32),
      cC: x0 => x0.ignoreCase,
      cD: s => {
        if (!/^\s*[+-]?(?:Infinity|NaN|(?:\.\d+|\d+(?:\.\d*)?)(?:[eE][+-]?\d+)?)\s*$/.test(s)) {
          return NaN;
        }
        return parseFloat(s);
      },
      cE: x0 => x0.ctrlKey,
      cF: x0 => x0.clientWidth,
      cG: (x0,x1,x2) => x0.set(x1,x2),
      cH: (x0,x1) => x0.getElementsByClassName(x1),
      cI: x0 => x0.imageBitmaps,
      cJ: x0 => x0.displayHeight,
      cK: x0 => x0.src,
      cL: x0 => x0.value,
      d: (o, p) => o[p],
      dB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Uint32Array) return 1;
        return 2;
      },
      dC: x0 => x0.multiline,
      dD: s => s.trim(),
      dE: x0 => x0.getBoundingClientRect(),
      dF: x0 => x0.isConnected,
      dG: x0 => x0.arrayBuffer(),
      dH: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmF32ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      dI: x0 => x0.canvasKitMaximumSurfaces,
      dJ: x0 => x0.format,
      dK: (x0,x1,x2,x3) => x0.addEventListener(x1,x2,x3),
      dL: x0 => x0.done,
      e: () => globalThis,
      eB: Function.prototype.call.bind(DataView.prototype.getInt32),
      eC: (string, token) => string.split(token),
      eD: x0 => x0.classList,
      eE: x0 => x0.y,
      eF: x0 => x0.head,
      eG: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof ArrayBuffer) return 1;
        if (globalThis.SharedArrayBuffer !== undefined &&
            o instanceof SharedArrayBuffer) {
          return 2;
        }
        return 3;
      },
      eH: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmF64ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      eI: (a, i) => a.splice(i, 1),
      eJ: (x0,x1,x2,x3,x4) => x0.getImageData(x1,x2,x3,x4),
      eK: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      eL: x0 => x0.cancel(),
      f: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      fB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Int32Array) return 1;
        return 2;
      },
      fC: o => o instanceof Array,
      fD: x0 => x0.relatedTarget,
      fE: x0 => x0.x,
      fF: (x0,x1) => { x0.content = x1 },
      fG: (x0,x1) => x0.fetch(x1),
      fH: (x0,x1) => x0.dispatchEvent(x1),
      fI: a => a.pop(),
      fJ: x0 => x0.data,
      fK: (x0,x1) => { x0.src = x1 },
      fL: x0 => x0.body,
      g: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      gB: o => o instanceof Uint16Array,
      gC: (a, i) => a[i],
      gD: x0 => x0.hasFocus(),
      gE: x0 => x0.top,
      gF: (x0,x1) => { x0.name = x1 },
      gG: x0 => x0.fontFallbackBaseUrl,
      gH: (x0,x1) => x0.createEvent(x1),
      gI: (o, offsetInBytes, lengthInBytes) => {
        var dst = new ArrayBuffer(lengthInBytes);
        new Uint8Array(dst).set(new Uint8Array(o, offsetInBytes, lengthInBytes));
        return new DataView(dst);
      },
      gJ: x0 => x0.naturalHeight,
      gK: x0 => x0.href,
      gL: x0 => x0.headers,
      h: (x0,x1) => ({addView: x0,removeView: x1}),
      hB: Function.prototype.call.bind(DataView.prototype.getUint16),
      hC: a => a.length,
      hD: x0 => x0.shiftKey,
      hE: x0 => x0.left,
      hF: (x0,x1) => x0.removeChild(x1),
      hG: (x0,x1,x2,x3) => x0.pushState(x1,x2,x3),
      hH: (x0,x1,x2,x3) => x0.initEvent(x1,x2,x3),
      hI: (a, s, e) => a.slice(s, e),
      hJ: x0 => x0.naturalWidth,
      hK: x0 => x0.location,
      hL: x0 => x0.signal,
      i: (l, r) => l === r,
      iB: o => o instanceof Int16Array,
      iC: (x0,x1) => x0.test(x1),
      iD: x0 => x0.body,
      iE: x0 => x0.scrollTop,
      iF: x0 => x0.firstChild,
      iG: x0 => x0.history,
      iH: x0 => x0.readText(),
      iI: (x0,x1) => x0.createElement(x1),
      iJ: x0 => x0.displayWidth,
      iK: x0 => x0.baseURI,
      iL: x0 => x0.hostElement,
      j: x0 => x0.random(),
      jB: Function.prototype.call.bind(DataView.prototype.getInt16),
      jC: x0 => x0.userAgent,
      jD: x0 => x0.visibilityState,
      jE: x0 => x0.offsetTop,
      jF: x0 => x0.viewConstraints,
      jG: x0 => x0.search,
      jH: x0 => x0.clipboard,
      jI: (x0,x1) => x0.append(x1),
      jJ: x0 => x0.data,
      jK: (x0,x1) => { x0.async = x1 },
      jL: x0 => x0.location,
      k: o => o,
      kB: o => o instanceof Uint8ClampedArray,
      kC: x0 => x0.navigator,
      kD: (x0,x1,x2) => x0.removeEventListener(x1,x2),
      kE: x0 => x0.scrollLeft,
      kF: x0 => x0.hostElement,
      kG: x0 => x0.location,
      kH: (x0,x1) => x0.writeText(x1),
      kI: (x0,x1,x2) => x0.insertRule(x1,x2),
      kJ: (x0,x1) => { x0.textBaseline = x1 },
      kK: (x0,x1) => { x0.charset = x1 },
      kL: (x0,x1) => x0.getModifierState(x1),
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
      lC: Function.prototype.call.bind(String.prototype.toLowerCase),
      lD: (a, l) => a.length = l,
      lE: x0 => x0.offsetLeft,
      lF: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      lG: x0 => x0.pathname,
      lH: x0 => x0.unlock(),
      lI: (x0,x1) => x0.add(x1),
      lJ: (x0,x1) => { x0.textAlign = x1 },
      lK: (x0,x1) => { x0.type = x1 },
      lL: x0 => x0.metaKey,
      m: () => globalThis.Math,
      mB: Function.prototype.call.bind(DataView.prototype.setInt32),
      mC: Object.is,
      mD: x0 => x0.disconnect(),
      mE: x0 => x0.offsetParent,
      mF: x0 => ({runApp: x0}),
      mG: (x0,x1,x2,x3) => x0.replaceState(x1,x2,x3),
      mH: (x0,x1) => x0.lock(x1),
      mI: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      mJ: (x0,x1) => { x0.height = x1 },
      mK: x0 => { globalThis.pdfiumWasmWorkerUrl = x0 },
      mL: x0 => x0.altKey,
      n: (x0,x1,x2,x3) => x0.addEventListener(x1,x2,x3),
      nB: Function.prototype.call.bind(DataView.prototype.setUint32),
      nC: x0 => x0.vendor,
      nD: x0 => new Intl.Locale(x0),
      nE: x0 => x0.offsetY,
      nF: () => typeof dartUseDateNowForTicks !== "undefined",
      nG: o => {
        const proto = Object.getPrototypeOf(o);
        return proto === Object.prototype || proto === null;
      },
      nH: x0 => x0.orientation,
      nI: (x0,x1,x2) => x0.addEventListener(x1,x2),
      nJ: (x0,x1) => { x0.width = x1 },
      nK: x0 => ({type: x0}),
      nL: x0 => x0.ctrlKey,
      o: b => !!b,
      oB: Function.prototype.call.bind(DataView.prototype.setInt16),
      oC: (x0,x1) => x0.createTextNode(x1),
      oD: x0 => x0.region,
      oE: x0 => x0.offsetX,
      oF: () => Date.now(),
      oG: o => Object.keys(o),
      oH: (x0,x1) => x0.querySelector(x1),
      oI: x0 => x0.preventDefault(),
      oJ: x0 => x0.width,
      oK: (x0,x1) => new Blob(x0,x1),
      oL: x0 => x0.isComposing,
      p: () => globalThis.document,
      pB: Function.prototype.call.bind(DataView.prototype.setUint16),
      pC: (x0,x1) => { x0.id = x1 },
      pD: x0 => x0.script,
      pE: (o, p, r) => o.replace(p, () => r),
      pF: () => 1000 * performance.now(),
      pG: x0 => x0.state,
      pH: (x0,x1) => { x0.title = x1 },
      pI: x0 => x0.createRange(),
      pJ: (x0,x1) => { x0.font = x1 },
      pK: x0 => globalThis.URL.createObjectURL(x0),
      pL: x0 => x0.code,
      q: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      qB: Function.prototype.call.bind(DataView.prototype.setUint8),
      qC: (x0,x1) => { x0.nonce = x1 },
      qD: x0 => x0.language,
      qE: (o, p, r) => o.replaceAll(p, () => r),
      qF: (x0,x1) => x0.requestAnimationFrame(x1),
      qG: x0 => x0.hash,
      qH: (x0,x1) => x0.vibrate(x1),
      qI: (x0,x1) => x0.selectNode(x1),
      qJ: () => globalThis.document,
      qK: x0 => x0.content,
      qL: x0 => x0.repeat,
      r: (x0,x1) => x0.focus(x1),
      rB: Function.prototype.call.bind(DataView.prototype.setInt8),
      rC: x0 => x0.nonce,
      rD: x0 => x0.languages,
      rE: x0 => x0.deltaMode,
      rF: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      rG: x0 => x0.state,
      rH: x0 => x0.content,
      rI: x0 => x0.getSelection(),
      rJ: x0 => x0.pop(),
      rK: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      rL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      s: () => ({}),
      sB: Function.prototype.call.bind(DataView.prototype.getInt8),
      sC: () => globalThis.window.flutterConfiguration,
      sD: (x0,x1) => x0.observe(x1),
      sE: x0 => x0.deltaY,
      sF: x0 => x0.now(),
      sG: (x0,x1) => x0.go(x1),
      sH: x0 => x0.document,
      sI: x0 => x0.removeAllRanges(),
      sJ: (x0,x1) => x0.writeText(x1),
      sK: (x0,x1) => x0.unregisterCallback(x1),
      sL: x0 => x0.userAgent,
      t: (o, p, v) => o[p] = v,
      tB: o => {
        if (o === null || o === undefined) return 0;
        if (o instanceof Int8Array) return 1;
        return 2;
      },
      tC: (x0,x1) => x0.attachShadow(x1),
      tD: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      tE: x0 => x0.deltaX,
      tF: x0 => x0.performance,
      tG: (x0,x1) => x0.querySelectorAll(x1),
      tH: (handle) => clearInterval(handle),
      tI: (x0,x1) => x0.addRange(x1),
      tJ: x0 => x0.clipboard,
      tK: (x0,x1) => x0.registerCallback(x1),
      tL: (x0,x1,x2,x3) => x0.open(x1,x2,x3),
      u: () => [],
      uB: (o, start, length) => new Float64Array(o.buffer, o.byteOffset + start, length),
      uC: (x0,x1) => x0.createElement(x1),
      uD: x0 => new ResizeObserver(x0),
      uE: x0 => x0.wheelDeltaY,
      uF: x0 => new Uint8Array(x0),
      uG: (x0,x1) => x0.removeProperty(x1),
      uH: (ms, c) =>
      setInterval(() => dartInstance.exports.$invokeCallback(c), ms),
      uI: () => globalThis.window,
      uJ: x0 => x0.navigator,
      uK: o => o.byteLength,
      uL: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      v: (a, i) => a.push(i),
      vB: (o, start, length) => new Float32Array(o.buffer, o.byteOffset + start, length),
      vC: x0 => x0.scale,
      vD: (x0,x1) => x0.getPropertyValue(x1),
      vE: x0 => x0.wheelDeltaX,
      vF: (x0,x1,x2) => x0.slice(x1,x2),
      vG: (x0,x1) => x0.add(x1),
      vH: () => Date.now(),
      vI: (x0,x1) => { x0.innerText = x1 },
      vJ: () => globalThis.window,
      vK: () => new FileReader(),
      vL: x0 => x0.remove(),
      w: x0 => new Int8Array(x0),
      wB: (o, start, length) => new Uint32Array(o.buffer, o.byteOffset + start, length),
      wC: x0 => x0.visualViewport,
      wD: x0 => globalThis.parseFloat(x0),
      wE: x0 => x0.bottom,
      wF: (x0,x1) => x0.decode(x1),
      wG: x0 => x0.data,
      wH: Function.prototype.call.bind(DataView.prototype.getBigInt64),
      wI: x0 => x0.offsetY,
      wJ: x0 => x0.close(),
      wK: (x0,x1) => x0.readAsArrayBuffer(x1),
      wL: x0 => x0.message,
      x: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const getValue = dartInstance.exports.$wasmI8ArrayGet;
        for (let i = 0; i < length; i++) {
          jsArray[jsArrayOffset + i] = getValue(wasmArray, wasmArrayOffset + i);
        }
      },
      xB: (o, start, length) => new Int32Array(o.buffer, o.byteOffset + start, length),
      xC: x0 => x0.devicePixelRatio,
      xD: (x0,x1) => x0.getComputedStyle(x1),
      xE: x0 => x0.right,
      xF: (x0,x1) => x0.adoptText(x1),
      xG: (x0,x1) => x0.removeAttribute(x1),
      xH: Function.prototype.call.bind(DataView.prototype.setBigInt64),
      xI: x0 => x0.offsetX,
      xJ: x0 => x0.close(),
      xK: x0 => x0.result,
      xL: x0 => x0.lastModified,
      y: x0 => new Uint8Array(x0),
      yB: (o, start, length) => new Uint16Array(o.buffer, o.byteOffset + start, length),
      yC: x0 => x0.height,
      yD: x0 => x0.documentElement,
      yE: x0 => x0.clientY,
      yF: x0 => x0.first(),
      yG: (x0,x1) => { x0.value = x1 },
      yH: (o, start, length) => new BigInt64Array(o.buffer, o.byteOffset + start, length),
      yI: x0 => x0.button,
      yJ: (x0,x1,x2,x3,x4,x5) => x0.createImageBitmap(x1,x2,x3,x4,x5),
      yK: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      yL: x0 => x0.size,
      z: x0 => new Uint8ClampedArray(x0),
      zB: (o, start, length) => new Int16Array(o.buffer, o.byteOffset + start, length),
      zC: x0 => x0.width,
      zD: x0 => x0.computedStyleMap(),
      zE: x0 => x0.clientX,
      zF: x0 => x0.next(),
      zG: (x0,x1) => { x0.value = x1 },
      zH: (a, l) => a.length = l,
      zI: x0 => x0.classList,
      zJ: (x0,x1) => x0.createImageBitmap(x1),
      zK: () => new XMLHttpRequest(),
      zL: x0 => x0.name,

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
