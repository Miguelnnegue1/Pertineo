"use strict";

const { contextBridge } = require("electron");

// API pública mínima. No se exponen ipcRenderer, Node.js ni objetos privilegiados.
contextBridge.exposeInMainWorld("pertineoDesktop", Object.freeze({
  platform: process.platform,
  isDesktop: true
}));
