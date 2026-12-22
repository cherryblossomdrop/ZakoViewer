import 'dart:convert';

import 'js_plugin_manifest.dart';

/// Internal bridge channel used by sandboxed JS to invoke controlled Dart host APIs.
const String kJsHostRequestChannel = '__zako_host__';

/// Internal bridge channel used by the IIFE invoker to return call results.
const String kJsCallResultChannel = '__zako_result__';

/// Generates the kernel lockdown bootstrap IIFE executed in each plugin's
/// isolated QuickJS-NG context before loading any plugin code.
String buildJsBootstrapLockdownScript({
  required String pluginId,
  required Set<JsPluginPermission> permissions,
  required JsSandboxPolicy policy,
  bool supportsWebViewTransport = true,
}) {
  final hasNetwork = permissions.contains(JsPluginPermission.network);
  final hasKv = permissions.contains(JsPluginPermission.kvStorage);
  final hasChallenge = permissions.contains(JsPluginPermission.webviewChallenge);
  final safePluginIdJson = jsonEncode(pluginId);

  return '''
(function () {
  "use strict";
  const _sendMessage = globalThis.sendMessage;
  const _jsonStringify = JSON.stringify;
  const _jsonParse = JSON.parse;
  const _Promise = Promise;
  const _PromiseResolve = Promise.resolve.bind(Promise);
  const _PromiseThen = Promise.prototype.then;
  const _ReflectApply = Reflect.apply;
  const _defineProperty = Object.defineProperty;
  const _getPrototypeOf = Object.getPrototypeOf;
  const _freeze = Object.freeze;
  const _create = Object.create;
  const _objectKeys = Object.keys;
  const _Error = Error;
  const _TypeError = TypeError;
  const _String = String;
  const _hasOwn = Object.prototype.hasOwnProperty;
  const _maxJsonBytes = ${policy.maxJsonPayloadBytes};
  const _pluginId = $safePluginIdJson;

  // Strip dangerous built-ins and quickjs_engine default global helpers.
  const _dangerousGlobals = [
    "eval",
    "Function",
    "Atomics",
    "SharedArrayBuffer",
    "WebAssembly",
    "Intl",
    "std",
    "os",
    "bjson",
    "print",
    "sendMessage",
    "setTimeout",
    "console",
    "__NATIVE_FLUTTER_JS__setTimeoutCount",
    "__NATIVE_FLUTTER_JS__setTimeoutCallbacks"
  ];
  for (let i = 0; i < _dangerousGlobals.length; i++) {
    const gName = _dangerousGlobals[i];
    try {
      delete globalThis[gName];
    } catch (_) {}
    if (gName in globalThis) {
      try {
        _defineProperty(globalThis, gName, {
          value: undefined,
          writable: false
        });
      } catch (_) {
        try {
          globalThis[gName] = undefined;
        } catch (_) {}
      }
    }
  }

  // Lock down all 4 hidden Function constructors so (()=>{}).constructor(...) cannot bypass.
  const _blockedCtor = function () {
    throw new _TypeError("Dynamic code generation is disabled in ZakoViewer sandbox");
  };
  const _ctorSamples = [
    function () {},
    async function () {},
    function* () {},
    async function* () {}
  ];
  for (let i = 0; i < _ctorSamples.length; i++) {
    const proto = _getPrototypeOf(_ctorSamples[i]);
    if (proto) {
      _defineProperty(proto, "constructor", {
        value: _blockedCtor,
        writable: false,
        configurable: false,
        enumerable: false
      });
    }
  }

  let _reqSeq = 0;
  const _pending = _create(null);

  function _safeStringify(value) {
    const encoded = _jsonStringify(value === undefined ? null : value);
    if (typeof encoded !== "string") {
      return "null";
    }
    if (encoded.length > _maxJsonBytes) {
      throw new _Error("Serialized JSON payload exceeds host limit");
    }
    return encoded;
  }

  function _sendHost(op, payload) {
    return new _Promise(function (resolve, reject) {
      if (typeof _sendMessage !== "function") {
        reject(new _Error("Host bridge unavailable"));
        return;
      }
      let payloadJson;
      try {
        payloadJson = _safeStringify(payload === undefined ? {} : payload);
      } catch (err) {
        reject(err instanceof _Error ? err : new _Error(_String(err)));
        return;
      }
      const reqId = ++_reqSeq;
      _pending[reqId] = { resolve: resolve, reject: reject };
      try {
        _sendMessage(
          "$kJsHostRequestChannel",
          _jsonStringify({ reqId: reqId, op: op, payloadJson: payloadJson })
        );
      } catch (err) {
        delete _pending[reqId];
        reject(err instanceof _Error ? err : new _Error(_String(err)));
      }
    });
  }

  function _settleHost(reqId, ok, dataOrError) {
    const entry = _pending[reqId];
    if (!entry) return;
    delete _pending[reqId];
    if (!ok) {
      entry.reject(new _Error(_String(dataOrError || "Host error")));
      return;
    }
    try {
      const parsed = dataOrError ? _jsonParse(dataOrError) : null;
      entry.resolve(parsed);
    } catch (err) {
      entry.reject(err instanceof _Error ? err : new _Error(_String(err)));
    }
  }

  function _denyPerm(permName) {
    return _Promise.reject(
      new _Error("Permission denied: plugin '" + _pluginId + "' lacks '" + permName + "'")
    );
  }

  const _host = _freeze({
    capabilities: _freeze({
      sdkVersion: "3.2.0-sdk.2",
      apiVersion: 1,
      supportsWebViewTransport: $supportsWebViewTransport,
      supportsClientHints: true,
      supportsProxyRouting: true,
      supportsFilterGroups: true,
      supportsToggleFilterGroup: true,
      supportsEntityFilter: true,
      supportsDetailGallery: true,
      supportsCoverHeaders: true,
      supportsContentRating: true,
      supportsVideoRatingMetrics: true,
      supportsPlaylist: true,
      supportsPaginatedComments: true
    }),
    http: _freeze({
      request: function (opts) {
        return $hasNetwork
          ? _sendHost("http.request", opts || {})
          : _denyPerm("network");
      }
    }),
    html: _freeze({
      select: function (html, css) {
        return _sendHost("html.select", { html: html, css: css });
      },
      selectAttr: function (html, css, attr) {
        return _sendHost("html.selectAttr", { html: html, css: css, attr: attr });
      }
    }),
    crypto: _freeze({
      md5: function (input) {
        return _sendHost("crypto.md5", { input: input });
      },
      sha256: function (input) {
        return _sendHost("crypto.sha256", { input: input });
      },
      hmacSha256: function (key, message) {
        return _sendHost("crypto.hmacSha256", { key: key, message: message });
      },
      randomHex: function (byteLength) {
        return _sendHost("crypto.randomHex", { byteLength: byteLength });
      },
      base64Encode: function (input) {
        return _sendHost("crypto.base64Encode", { input: input });
      },
      base64Decode: function (input) {
        return _sendHost("crypto.base64Decode", { input: input });
      },
      aesDecrypt: function (cipherBase64, key, iv, mode, options) {
        const payload = {
          cipherBase64: cipherBase64,
          key: key,
          iv: iv === undefined ? "" : iv,
          mode: mode === undefined ? "cbc" : mode
        };
        if (options && typeof options === "object") {
          payload.options = options;
        }
        return _sendHost("crypto.aesDecrypt", payload);
      }
    }),
    codec: _freeze({
      base64Encode: function (text) {
        return _sendHost("codec.base64Encode", { text: text });
      },
      base64Decode: function (input) {
        return _sendHost("codec.base64Decode", { input: input });
      },
      base64UrlEncode: function (text) {
        return _sendHost("codec.base64UrlEncode", { text: text });
      },
      base64UrlDecode: function (input) {
        return _sendHost("codec.base64UrlDecode", { input: input });
      },
      base64ToHex: function (input) {
        return _sendHost("codec.base64ToHex", { input: input });
      },
      hexToBase64: function (hex) {
        return _sendHost("codec.hexToBase64", { hex: hex });
      },
      decodeHtmlEntities: function (html) {
        return _sendHost("codec.decodeHtmlEntities", { html: html });
      },
      parseSetCookies: function (setCookieHeader) {
        return _sendHost("codec.parseSetCookies", { setCookieHeader: setCookieHeader });
      },
      mergeCookieHeader: function (existingCookie, setCookieHeader) {
        return _sendHost("codec.mergeCookieHeader", {
          existingCookie: existingCookie === undefined ? "" : existingCookie,
          setCookieHeader: setCookieHeader === undefined ? "" : setCookieHeader
        });
      },
      resolveUrl: function (baseUrl, relativeUrl) {
        return _sendHost("codec.resolveUrl", {
          baseUrl: baseUrl === undefined ? "" : baseUrl,
          relativeUrl: relativeUrl === undefined ? "" : relativeUrl
        });
      }
    }),
    hls: _freeze({
      parseM3u8: function (content, baseUrl, durationSec) {
        const payload = {
          content: content,
          baseUrl: baseUrl === undefined ? "" : baseUrl
        };
        if (typeof durationSec === "number") {
          payload.durationSec = durationSec;
        }
        return _sendHost("hls.parseM3u8", payload);
      }
    }),
    log: function (level, msg) {
      return _sendHost("log", { level: level, msg: msg });
    },
    kv: _freeze({
      get: function (key) {
        return $hasKv ? _sendHost("kv.get", { key: key }) : _denyPerm("kvStorage");
      },
      set: function (key, value) {
        return $hasKv
          ? _sendHost("kv.set", { key: key, value: value })
          : _denyPerm("kvStorage");
      },
      remove: function (key) {
        return $hasKv
          ? _sendHost("kv.remove", { key: key })
          : _denyPerm("kvStorage");
      }
    }),
    throwChallenge: function (url) {
      return $hasChallenge
        ? _sendHost("challenge.throw", { url: url })
        : _denyPerm("webviewChallenge");
    }
  });

  _defineProperty(globalThis, "host", {
    value: _host,
    writable: false,
    configurable: false,
    enumerable: true
  });

  function _invokeExport(callId, methodName, argsJson) {
    function _emit(ok, payload) {
      try {
        _sendMessage(
          "$kJsCallResultChannel",
          _jsonStringify({
            callId: callId,
            ok: ok,
            resultJson: ok ? payload : null,
            error: ok ? null : _String(payload)
          })
        );
      } catch (_) {}
    }

    try {
      const pluginObj = globalThis.plugin;
      if (methodName === "__zakoInspectExports") {
        const exported = [];
        if (pluginObj && typeof pluginObj === "object") {
          const keys = _objectKeys(pluginObj);
          for (let i = 0; i < keys.length; i++) {
            const k = keys[i];
            if (typeof pluginObj[k] === "function") {
              exported.push(k);
            }
          }
        } else {
          const gKeys = _objectKeys(globalThis);
          for (let i = 0; i < gKeys.length; i++) {
            const k = gKeys[i];
            if (k !== "host" && typeof globalThis[k] === "function") {
              exported.push(k);
            }
          }
        }
        _emit(true, _safeStringify(exported));
        return;
      }
      const parsedArgs = argsJson ? _jsonParse(argsJson) : null;
      let fn = null;
      if (pluginObj && typeof pluginObj === "object" && _hasOwn.call(pluginObj, methodName)) {
        fn = pluginObj[methodName];
      } else if (_hasOwn.call(globalThis, methodName)) {
        fn = globalThis[methodName];
      }
      if (typeof fn !== "function") {
        _emit(false, "Exported method not found: " + _String(methodName));
        return;
      }
      const callArgs = Array.isArray(parsedArgs)
        ? parsedArgs
        : (parsedArgs === null || parsedArgs === undefined ? [] : [parsedArgs]);
      const rawOut = _ReflectApply(fn, pluginObj || undefined, callArgs);
      const settled = _PromiseResolve(rawOut);
      _ReflectApply(_PromiseThen, settled, [
        function (val) {
          try {
            _emit(true, _safeStringify(val));
          } catch (err) {
            _emit(false, err && err.message ? err.message : _String(err));
          }
        },
        function (err) {
          _emit(false, err && err.message ? err.message : _String(err));
        }
      ]);
    } catch (err) {
      _emit(false, err && err.message ? err.message : _String(err));
    }
  }

  return [_invokeExport, _settleHost];
})();
''';
}
