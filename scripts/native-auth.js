import { App } from "@capacitor/app";
import { Browser } from "@capacitor/browser";
import { Capacitor } from "@capacitor/core";
import { sha256 } from "@noble/hashes/sha256";

const CALLBACK_PREFIX = "com.pertineo.app://auth/callback";
const pendingCallbacks = [];
let callbackHandler;

function base64UrlEncode(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g,"-").replace(/\//g,"_").replace(/=+$/,"");
}

function createPkcePair() {
  const random = new Uint8Array(32);
  crypto.getRandomValues(random);
  const verifier = base64UrlEncode(random);
  const challenge = base64UrlEncode(sha256(new TextEncoder().encode(verifier)));
  return { verifier, challenge };
}

function deliverCallback(url) {
  if (typeof url !== "string" || !url.startsWith(CALLBACK_PREFIX)) return;
  if (callbackHandler) {
    void callbackHandler(url);
  } else {
    pendingCallbacks.push(url);
  }
  void Browser.close();
}

if (Capacitor.isNativePlatform()) {
  void App.addListener("appUrlOpen", event => deliverCallback(event.url))
    .catch(error => console.error("No se pudo registrar el retorno OAuth nativo:", error));
  void App.getLaunchUrl()
    .then(result => {
      if (result && result.url) deliverCallback(result.url);
    })
    .catch(error => console.error("No se pudo leer el enlace de inicio OAuth:", error));
}

window.pertineoNativeAuth = {
  isNative: () => Capacitor.isNativePlatform(),
  createPkcePair,
  open: async url => {
    if (!Capacitor.isNativePlatform()) return false;
    await Browser.open({ url });
    return true;
  },
  onCallback: handler => {
    if (typeof handler !== "function") throw new TypeError("El receptor de OAuth debe ser una función.");
    callbackHandler = handler;
    while (pendingCallbacks.length) void handler(pendingCallbacks.shift());
  }
};
