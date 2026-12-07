# PathHome

PathHome es una aplicación web construida con **Ionic** y **Angular** para apoyar el seguimiento del proceso de adopción. Reúne herramientas para familias solicitantes, instituciones, profesionales de psicología y administración. Utiliza **Supabase** para autenticación, datos, archivos y funciones del servidor.

## Equipo

- **Eliezer de Jesús Ramos Méndez**, No. 17
- **Gianni Subervi Alcántara**, No. 20

## Funciones presentes en el código

- **Familia:** perfil, documentos, citas, notificaciones, seguimiento y acceso al catálogo sujeto a autorización.
- **Institución:** expedientes familiares, perfiles infantiles, citas, informes y notificaciones.
- **Psicología:** asignación y seguimiento de casos, citas e informes psicológicos.
- **Administración:** revisión de verificaciones, consulta de usuarios y expedientes familiares.
- **Funciones generales:** registro e inicio de sesión, control de acceso por rol y asistencia familiar mediante una función de servidor.

El formulario digital de solicitud de adopción tiene cinco pasos y conserva las respuestas en memoria mientras la vista permanece abierta. El guardado permanente y el envío todavía no están integrados. En Institución, algunas métricas, actividades y datos son demostrativos; en Administración, Reportes se identifica como demostración y Citas presenta un estado vacío. Revisa los avisos de cada pantalla para distinguir datos demostrativos de registros reales.

## Tecnologías y dependencias

Las versiones siguientes son las versiones resueltas en `PathHome/package-lock.json` (lockfile versión 3). `npm ci` instala esas versiones. El `package.json` declara rangos para algunas dependencias, por lo que el lockfile debe mantenerse junto con él.

### Dependencias de ejecución

| Paquete | Versión bloqueada |
| --- | ---: |
| `@angular/common` | `22.2.3` |
| `@angular/compiler` | `22.2.3` |
| `@angular/core` | `22.2.3` |
| `@angular/forms` | `22.2.3` |
| `@angular/platform-browser` | `22.2.3` |
| `@angular/router` | `22.2.3` |
| `@capacitor/app` | `8.1.2` |
| `@capacitor/core` | `8.6.0` |
| `@capacitor/haptics` | `8.0.2` |
| `@capacitor/keyboard` | `8.0.6` |
| `@capacitor/status-bar` | `8.0.4` |
| `@ionic/angular` | `9.0.10` |
| `@supabase/supabase-js` | `2.118.0` |
| `ionicons` | `8.1.0` |
| `rxjs` | `7.8.2` |
| `tslib` | `2.8.1` |

### Dependencias de desarrollo

| Paquete | Versión bloqueada |
| --- | ---: |
| `@angular/build` | `22.2.4` |
| `@angular/cli` | `22.2.4` |
| `@angular/compiler-cli` | `22.2.3` |
| `@angular/language-service` | `22.2.3` |
| `@capacitor/cli` | `8.6.0` |
| `@ionic/angular-toolkit` | `13.0.0` |
| `@ionic/eslint-config` | `0.5.0` |
| `@ionic/prettier-config` | `4.0.0` |
| `@playwright/test` | `1.64.1` |
| `@types/node` | `24.19.2` |
| `angular-eslint` | `22.6.0` |
| `eslint` | `10.13.0` |
| `jsdom` | `30.1.3` |
| `prettier` | `3.9.10` |
| `supabase` | `3.4.0` |
| `typescript` | `6.0.3` |
| `typescript-eslint` | `8.72.1` |
| `vitest` | `5.0.5` |

## Requisitos

- Git.
- Node.js compatible con Angular CLI y Angular Build del proyecto: `^22.22.3`, `^24.15.0` o `>=26.0.0`.
- npm compatible con la versión de Node.js. El repositorio no fija una versión de npm.
- Un proyecto Supabase para probar las funciones conectadas.
- Para generar la APK Android: JDK 21 y Android SDK Platform 36. `scripts/android-apk.ps1` detecta las instalaciones locales de Windows y genera una APK de depuración.

## Clonar el repositorio

La raíz del repositorio contiene este README y la carpeta `documentacion/`. El proyecto Ionic/Angular está un nivel más adentro, en `PathHome/`.

```bash
git clone https://github.com/ramosmendezeliezerdejesus-byte/PathHome.git
cd PathHome
cd PathHome
```

El primer `cd` entra en la raíz Git recién clonada; el segundo entra en la carpeta de la aplicación, donde están `package.json` y `package-lock.json`.

## Instalar dependencias

Desde la carpeta de la aplicación (`PathHome/PathHome/` en el árbol del repositorio):

```bash
npm ci
```

No hace falta instalar Ionic CLI globalmente: los scripts utilizan las herramientas locales del proyecto.

## Configurar Supabase

El cliente Angular lee la configuración de estos archivos:

- `PathHome/src/environments/environment.ts` durante desarrollo.
- `PathHome/src/environments/environment.prod.ts` en compilaciones de producción.

Configura los campos `supabaseUrl` y `supabasePublishableKey` con los valores del proyecto Supabase. No pongas contraseñas, tokens ni claves `service_role` en Angular: el código del navegador se distribuye a los usuarios. Una clave publishable/anon es una credencial de cliente y no sustituye las políticas de seguridad de Supabase. No publiques secretos en GitHub.

Las Edge Functions están en `PathHome/supabase/functions/`. Según la función, requieren variables del lado servidor como `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY` y `GEMINI_API_KEY`. Configúralas en el entorno seguro de las Edge Functions; no las copies a los archivos Angular ni a este README. `PathHome/supabase/config.toml` contiene configuración versionada de funciones.

Las consultas dependen de tablas, funciones RPC, políticas RLS y buckets de Storage descritos en los archivos SQL de `PathHome/supabase/`. Antes de aplicar un script, revisa sus comentarios y compara los objetos con el estado actual del proyecto. No vuelvas a ejecutar cambios sobre una base de datos con datos sin confirmar primero qué objetos ya están instalados.

## Ejecutar en desarrollo

Desde la carpeta de la aplicación:

```bash
npm start
```

El script ejecuta `ng serve --port 59525`. Abre <http://localhost:59525> en el navegador.

## Generar una compilación

Desde la carpeta de la aplicación:

```bash
npm run build
```

El script ejecuta `ng build`. La configuración de producción es la predeterminada en `angular.json`, reemplaza el entorno de desarrollo por `environment.prod.ts` y genera archivos en `PathHome/www/`. La carpeta `www/` está excluida de Git.

Otros scripts definidos en `package.json`:

```bash
npm run lint
npm run test:unit
npm run test:e2e
npm test
```

`npm test` ejecuta las pruebas unitarias y de extremo a extremo. Que un comando aparezca aquí no significa que se haya ejecutado o aprobado en esta revisión.

## Estructura general

```text
README.md
documentacion/
  Documentacion_General_PathHome.docx
PathHome/
  package.json
  package-lock.json
  angular.json
  ionic.config.json
  capacitor.config.ts
  src/
    app/
      admin/          Administración
      catalogo/       Catálogo familiar
      core/           Autenticación, guards y Supabase
      dashboard/      Panel familiar
      institucion/    Panel institucional
      landing/        Página de entrada
      login/          Inicio y recuperación de sesión
      psychologist/   Panel de psicología
      registro/       Registro y verificación
      shared/         Componentes compartidos
    assets/           Imágenes e iconos
    environments/     Configuración de entorno
    global.scss       Estilos globales
  supabase/
    schema.sql        Esquema inicial
    *.sql             Scripts complementarios
    functions/        Edge Functions
```

## Base de datos y diagrama

`PathHome/supabase/schema.sql` es el esquema inicial. Crea `profiles` y `verification_requests`, funciones y triggers para crear y actualizar perfiles, políticas RLS para esos objetos y políticas para documentos de verificación. **No contiene registros reales ni es un respaldo integral de los datos.** Los demás scripts SQL añaden partes de los flujos familiar, institucional, psicológico, de notificaciones, perfiles infantiles y administración.

No se encontró un diagrama entidad-relación en el repositorio. Su incorporación queda pendiente; un diagrama inferido del SQL no debe tratarse como diagrama oficial aprobado.

## Consideraciones

- Las rutas principales están protegidas por guards y el catálogo familiar tiene controles de acceso. No elimines esas protecciones para probar pantallas.
- Las políticas RLS, restricciones y funciones de Supabase forman parte de la protección de datos; ocultar una pantalla en Angular no basta para controlar el acceso.
- El formulario digital todavía no guarda borradores permanentemente ni envía una solicitud real.
- Algunos módulos muestran datos demostrativos, que no representan expedientes o perfiles reales.
- El proyecto Android de Capacitor está incluido. Desde la carpeta de la aplicación, `npm run android:apk` crea `android/app/build/outputs/apk/debug/app-debug.apk`; es una compilación de depuración, no una versión firmada para publicar en Play Store.
- En Supabase > Authentication > URL Configuration, agrega `com.pathhome.app://login-callback` a Redirect URLs para habilitar el regreso a la app desde Google y los enlaces de confirmación de correo.
- No se incluye un proyecto nativo de iOS.
- La configuración de Supabase necesaria para el proyecto y el diagrama entidad-relación deben ser proporcionados o aprobados por el equipo.

## Documentación general

Consulta la [documentación general](documentacion/Documentacion_General_PathHome.docx) para la presentación del equipo, la guía técnica y la explicación de los scripts SQL.
