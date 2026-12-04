import { getApps, initializeApp } from "firebase/app";
import { getAnalytics, isSupported } from "firebase/analytics";

const firebaseConfig = {
  apiKey: "AIzaSyA8Tbc3SKxSXvpG4qQq1lCFCXbZd0a5vYk",
  authDomain: "pertineo-servis.firebaseapp.com",
  projectId: "pertineo-servis",
  storageBucket: "pertineo-servis.firebasestorage.app",
  messagingSenderId: "48994697552",
  appId: "1:48994697552:web:7f74fe15bcda952ae7ec55",
  measurementId: "G-Q3JZHRHR0N"
};

const runtime = {
  app: null,
  analytics: null,
  status: "initializing",
  error: null
};
window.pertineoFirebase = runtime;

async function initializeFirebase() {
  try {
    runtime.app = getApps().find(app => app.name === "[DEFAULT]") || initializeApp(firebaseConfig);
    if (!await isSupported()) {
      runtime.status = "unsupported";
      console.info("Firebase Analytics no está disponible en este entorno.");
      return;
    }
    runtime.analytics = getAnalytics(runtime.app);
    runtime.status = "ready";
  } catch (error) {
    runtime.status = "error";
    runtime.error = error instanceof Error ? error.message : String(error);
    console.error("No se pudo inicializar Firebase Analytics:", error);
  }
}

void initializeFirebase().finally(() => {
  window.dispatchEvent(new CustomEvent("pertineo:firebase-ready", {
    detail: { status: runtime.status }
  }));
});
