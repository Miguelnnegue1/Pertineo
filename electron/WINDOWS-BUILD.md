# PERTINEO Windows Desktop Edition

## Compilar en GitHub Actions

La compilación de Windows se ejecuta en un runner Windows de GitHub Actions y utiliza el código de esta rama. No modifica la rama `main`.

### Requisitos de configuración

En GitHub, abre **Settings → Secrets and variables → Actions** y configura:

- `SUPABASE_URL`: URL HTTPS del proyecto Supabase.
- `SUPABASE_ANON_KEY`: clave pública `sb_publishable_...` o clave legacy `anon`. Nunca uses `service_role` ni una clave secreta.

El proceso valida que la URL sea HTTPS y que la clave sea pública antes de empaquetar. El servidor necesita estos valores para conectar la aplicación con el proyecto de producción.

### Lanzar compilación

1. Abre la pestaña **Actions** del repositorio.
2. Selecciona **Compilar PERTINEO Windows Desktop**.
3. Pulsa **Run workflow** y selecciona `windows-desktop-edition`.
4. Espera a que terminen las pruebas y el empaquetado.
5. Descarga el artefacto **PERTINEO-Windows-x64** desde el resumen de la ejecución.

El instalador se genera en `APPS/Windows/PERTINEO-Setup-<versión>-x64.exe`.

## Funciones de escritorio incluidas

- Ventana Electron con aislamiento de contexto, Node integration deshabilitada y preload sandboxed.
- Bandeja del sistema de Windows.
- Cerrar la ventana oculta la aplicación en la bandeja; no finaliza el proceso.
- Menú para abrir, ocultar, activar/desactivar inicio con Windows y salir.
- Bloqueo de instancias duplicadas.
- Inicio minimizado cuando Windows inicia la aplicación.
- Registro del protocolo `com.pertineo.app://` para el retorno de OAuth.
- Instalador NSIS x64 con accesos directos de escritorio y menú Inicio.

## Configuración de Supabase en una instalación local

La compilación de CI genera `electron/public-config.json` con la URL y la clave pública. Si se ejecuta una compilación local sin ese archivo, el servidor puede configurarse mediante un archivo `.env` en la carpeta de datos de usuario de PERTINEO. Nunca coloques una clave privilegiada en el cliente.

## Alcance de las notificaciones

La app conserva el service worker y el sistema Web Push que ya existían en la aplicación. La entrega de notificaciones push depende de que el proyecto tenga configuradas las claves VAPID, el servicio push y los permisos del usuario. La bandeja del sistema no sustituye esa infraestructura.

## Firma y tiendas

El instalador generado sin certificado es apto para pruebas, pero no se considera firmado ni certificado. Para distribución pública, configura firma Authenticode y completa por separado la validación y los requisitos de la tienda de destino. El artefacto NSIS no equivale por sí mismo a un paquete MSIX de Microsoft Store.
