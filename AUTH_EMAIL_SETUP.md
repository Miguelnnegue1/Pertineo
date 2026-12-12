# Configuración de correo y retorno de autenticación de PERTINEO

La aplicación ya distingue los errores devueltos por Supabase, el registro repetido y la solicitud de código para una cuenta existente. Para completar la entrega de mensajes a cualquier usuario hace falta configurar un servidor SMTP propio en el proyecto activo.

## 1. Configurar el remitente SMTP de producción

Abre [Supabase → Auth → SMTP Settings](https://supabase.com/dashboard/project/ubrzwhldkxwafnpgvxsy/auth/smtp).

El remitente de prueba incluido por Supabase no es un servicio de correo de producción y limita la entrega a destinatarios autorizados del equipo. Activa **Custom SMTP** con un proveedor de correo transaccional y utiliza un dominio remitente verificado.

Introduce los datos SMTP que entrega ese proveedor:
- Host y puerto.
- Usuario SMTP.
- Contraseña SMTP.
- Dirección remitente y nombre del remitente.

La contraseña SMTP debe quedar únicamente en la configuración privada de Supabase. No se debe guardar en el repositorio, en el navegador, en el APK ni en variables públicas. No desactives la confirmación de correo para esquivar el problema.

## 2. Pegar las plantillas de correo

Abre [Supabase → Auth → Email Templates](https://supabase.com/dashboard/project/ubrzwhldkxwafnpgvxsy/auth/templates).

En **Confirm signup**, pega el contenido de `supabase/email-templates/confirm-signup.html`.

En **Magic Link**, pega el contenido de `supabase/email-templates/magic-link.html`.

Las dos plantillas incluyen `{{ .Token }}` para el código de seis cifras y `{{ .ConfirmationURL }}` para el enlace alternativo. El flujo de acceso por código usa la plantilla Magic Link; el código de activación de una cuenta nueva usa Confirm signup.

## 3. Permitir que los enlaces vuelvan a la aplicación Android

Abre [Supabase → Auth → URL Configuration](https://supabase.com/dashboard/project/ubrzwhldkxwafnpgvxsy/auth/url-configuration) y añade esta dirección exactamente a **Redirect URLs**:

```
com.pertineo.app://auth/callback
```

Añade también los dominios reales desde los que sirves la versión web, por ejemplo:

```
https://www.pertineo.com/**
https://pertineo-z9ol.onrender.com/**
http://localhost:3000/**
```

El dominio público debe coincidir con el dominio que utiliza la aplicación en producción. La URL personalizada de Android es una entrada adicional; no sustituye la URL web del sitio.

## 4. Prueba de aceptación obligatoria

1. Guarda SMTP y ambas plantillas.
2. Crea una cuenta nueva con un correo que no exista previamente en PERTINEO.
3. Comprueba que llega el mensaje a Recibidos o Spam y que contiene el código de seis cifras.
4. Introduce el código. Debe activarse la cuenta y abrirse la sesión.
5. Cierra sesión, solicita **Solicitar código de acceso**, introduce el código recibido y comprueba que la sesión vuelve a iniciarse.
6. Repite la prueba del enlace desde un teléfono Android para verificar que abre PERTINEO.

## Qué confirma la aplicación y qué no

Una respuesta HTTP 200 de Auth indica que Supabase aceptó una petición, pero no es un recibo SMTP ni confirma que el mensaje haya llegado a la bandeja. La aplicación ya no presenta esa respuesta como entrega confirmada y conserva el código/mensaje de error de Supabase cuando el servidor devuelve un fallo.

La entrega final sigue pendiente hasta guardar las credenciales SMTP del proveedor y realizar la prueba con un destinatario real. No hay credenciales SMTP disponibles en el repositorio, por lo que no se han inventado ni almacenado.
