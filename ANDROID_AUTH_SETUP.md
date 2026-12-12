# Configuración de correo y enlaces de autenticación de PERTINEO

La aplicación ya envía los parámetros de retorno correctos para web y Android y acepta el retorno nativo en `com.pertineo.app://auth/callback`. Para que Supabase entregue los correos a cualquier usuario y el enlace pueda abrir la app, termina esta configuración en el panel del proyecto.

## 1. Activar un proveedor SMTP propio

Abre [Auth → SMTP Settings](https://supabase.com/dashboard/project/ubrzwhldkxwafnpgvxsy/auth/smtp).

El servicio de correo de prueba de Supabase no es un servidor de correo para producción: limita la entrega a direcciones autorizadas del equipo y tiene una cuota muy baja. Para usuarios reales activa **Custom SMTP** con un proveedor de correo transaccional (por ejemplo Resend, Brevo, Postmark, SendGrid o Amazon SES).

Introduce los datos entregados por el proveedor:
- SMTP host.
- Puerto TLS recomendado por el proveedor.
- Usuario SMTP.
- Contraseña SMTP.
- Dirección remitente y nombre del remitente, usando un dominio verificado.

No pongas la contraseña SMTP en `index.html`, variables públicas `VITE_*`, GitHub ni en la aplicación Android. Debe quedar únicamente en la configuración privada de Supabase. Tras guardar, utiliza el botón de reenvío de verificación de PERTINEO para probar una dirección que no pertenezca al equipo.

## 2. Activar el código de seis dígitos

Abre [Auth → Email Templates](https://supabase.com/dashboard/project/ubrzwhldkxwafnpgvxsy/auth/templates). En la plantilla **Confirm signup**, pega el contenido completo del archivo `supabase/email-templates/confirm-signup.html` de este repositorio.

Es importante conservar ambas variables:
- `{{ .Token }}` muestra el código que el usuario escribe en PERTINEO.
- `{{ .ConfirmationURL }}` conserva el enlace de confirmación de un solo uso.

Guarda la plantilla. No desactives la confirmación de correo para evitar el paso de seguridad.

## 3. Permitir que los enlaces regresen a Android

Abre [Auth → URL Configuration](https://supabase.com/dashboard/project/ubrzwhldkxwafnpgvxsy/auth/url-configuration) y añade exactamente esta dirección a **Redirect URLs**:

```
com.pertineo.app://auth/callback
```

Añade también los orígenes web que realmente utilices, por ejemplo:

```
https://www.pertineo.com/**
https://pertineo-z9ol.onrender.com/**
http://localhost:3000/**
```

La URL de sitio (Site URL) debe ser el dominio web público que sirve la versión web de PERTINEO. No sustituyas la dirección Android por la URL de sitio: es una dirección adicional permitida.

## 4. Prueba recomendada

1. Instala la compilación Android más reciente.
2. En la app, crea una cuenta con una dirección externa al equipo de Supabase.
3. Comprueba que llega el correo, tanto en Recibidos como en Spam.
4. Introduce el código de seis dígitos en PERTINEO. Como alternativa, abre el botón de confirmación desde el correo y verifica que Android retoma la app.
5. Cierra sesión, vuelve a iniciar sesión con esa cuenta y comprueba la restauración de la sesión.

El código de la app no puede configurar ni verificar las credenciales SMTP de tu proveedor desde el repositorio. La entrega real del correo queda pendiente hasta completar los pasos 1 y 2 en el panel privado de Supabase.
