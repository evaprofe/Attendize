# Tarea 5 · Manual de despliegue de Moderniza en AWS

Manual paso a paso del kit. El script `tarea5.sh` ejecuta las órdenes de AWS por vosotros; **vuestro trabajo es completar sus `TODO`, comprobar cada resultado y documentarlo**. Leed lo que hace cada paso antes de lanzarlo: en la defensa tendréis que explicarlo.

## 0. Antes de empezar

- **Terminal:** todas las órdenes se ejecutan en **Git Bash** (Windows) o en una terminal de Linux/macOS, **desde la raíz del repositorio**. Git Bash se reconoce porque la ventana pone *MINGW64* y el indicador termina en `$`. En CMD o PowerShell (indicador `>`) no funcionan.
- **Pegar órdenes:** en Git Bash, con clic derecho → *Paste* o con *Mayús + Insert*. Si aparece `~` o `^[[200~` delante de la orden, borradlo.
- **Docker Desktop** arrancado y vuestro proyecto en marcha (`docker compose up -d`).
- **AWS CLI v2** instalada. Comprobadlo con `aws --version`. Si no está, instaladla desde la página oficial de AWS (*Install or update the AWS CLI* → Windows → `AWSCLIV2.msi`) y **cerrad y abrid Git Bash**.
- **Learner Lab:** *Start Lab* y esperad a que el punto junto a *AWS* esté en verde. Cada sesión dura 4 horas.
- **Credenciales (en cada sesión):** *AWS Details* → *AWS CLI: Show*. Copiad **solo** el bloque que empieza por `[default]` (4 líneas) y guardadlo:

  ```bash
  mkdir -p ~/.aws && notepad ~/.aws/credentials
  ```

  Comprobación: `wc -l ~/.aws/credentials` debe dar **4**. Si copiasteis el panel entero, el script fallará con *Unable to parse config file*.

- **Identificador:** una sola vez, con minúsculas y números (será parte del nombre de vuestros recursos):

  ```bash
  bash moderniza/deploy/aws/tarea5.sh inicio anagarcia
  ```

En adelante, `T5` significa `bash moderniza/deploy/aws/tarea5.sh`.

## 1. Preparación en vuestro ordenador

| Paso | Orden | Qué hace | Qué guardáis para la documentación |
|---|---|---|---|
| Validar | `T5 validar` | Ejecuta `sql/validar-migracion.sql` (con vuestros `TODO T5-1` a `T5-3`) sobre la base local | `~/copias-moderniza/validacion-origen.txt` |
| Copia | `T5 copia` | Para Attendize y Moderniza, vuelca `attendize` y calcula el hash SHA-256 | Hash, tamaño y hora de inicio y fin |
| Versión | `T5 version` | Con `git status` limpio, crea y sube la etiqueta `tarea-05-rc1` y construye la imagen **sobre ese commit** | Commit e identificador de la imagen |

El volcado queda en `~/copias-moderniza`, **fuera del repositorio**: nunca se sube a GitHub.

## 2. Despliegue en AWS

| Paso | Orden | Qué hace | TODO | Tiempo (ensayo) |
|---|---|---|---|---|
| Conexión | `T5 b0` | Comprueba credenciales y lista lo que ya existe. No crea nada | | segundos |
| ECR | `T5 b1` | Crea el repositorio privado `moderniza-<alumno>` y sube la imagen (`tarea-05-rc1` y el commit) | | 1 min |
| Red | `T5 b2` | Grupos `moderniza-ec2-sg` (80 y 443) y `moderniza-rds-sg` | **T5-4**: 3306 solo desde el grupo de EC2 | segundos |
| RDS | `T5 b3` | Instancia RDS MySQL privada con copias automáticas. Genera la contraseña maestra en `~/copias-moderniza/rds-maestra.txt` sin mostrarla | **T5-5**: creación de la instancia | 8 min |
| EC2 | `T5 b4` | Servidor Amazon Linux 2023 `t3.small` con `LabInstanceProfile`, Docker (`instalar-ec2.sh`) y los archivos del kit. Muestra la IP y el dominio | | 4 min |
| Secretos | `T5 b5` | Genera `APP_KEY` y la contraseña de `moderniza_app` y guarda los 6 parámetros en Parameter Store | **T5-6**: tipos *SecureString* / *String* | segundos |
| Migración | `T5 b6` | Bucket S3 privado, comprueba el hash en EC2, crea `moderniza_app`, importa la copia en RDS y compara la validación | **T5-8** (en `remoto.sh`): importación | 1 min |
| Despliegue | `T5 b7` | Genera `.env.production`, arranca Moderniza y Caddy, `migrate --force`, escritura en RDS y pruebas de humo | | 2 min |
| Recuperación | `T5 b8` | Instantánea de RDS, restauración en **otra** instancia, validación y aplicación contra ella. Prepara la imagen de `tarea-04-entrega` | **T5-7**: restauración | 20 min |
| Vuelta atrás | `T5 b9` | Cambia a `tarea-04-entrega`, comprueba y vuelve a `tarea-05-rc1` | | 1 min |
| Retirada | `T5 b10` | **Borra todo** (pide escribir `BORRAR`). Solo cuando lo indique el profesorado | | 10 min |
| Estado | `T5 estado` | Resume lo que hay creado | | segundos |

Cada paso escribe su salida en pantalla y en `~/copias-moderniza/tarea5.log`. Si un `TODO` está sin completar, el paso se detiene con *Falta completar TODO T5-x*.

**Dirección de la aplicación:** `https://<IP con guiones>.sslip.io` (la muestran `b4` y `b7`). Caddy obtiene un certificado real de Let's Encrypt.

**Cómo se administra EC2 sin SSH:** los pasos `b6` a `b10` envían `remoto.sh` a la instancia con **Session Manager** (`aws ssm send-command`). El puerto 22 está cerrado. Para verlo vosotros: consola de EC2 → la instancia → *Conectar* → *Session Manager*.

## 3. Comprobaciones que hacéis vosotros

Además de lo que imprime el script:

1. **Datos:** `diff` de validación *Sin diferencias* (`b6` y `b8`). Si hay diferencias, explicadlas.
2. **Navegador:** iniciad sesión con un organizador de vuestros datos. Comprobad el programa de sesiones (Tarea 3), publicar y retirar, la regla de sala sin solapes y el programa público (Tarea 4), y que un organizador de otra cuenta no ve vuestros eventos.
3. **Seguridad:** en la consola, RDS → *Conectividad*: *Accesible públicamente: No*. Grupos de seguridad: solo 80/443 en EC2 y solo 3306 desde EC2 en RDS. Parameter Store: secretos como *SecureString*.
4. **Versión:** el *digest* de ECR (`b1`) corresponde a la imagen construida sobre `tarea-05-rc1`.
5. **Registros:** consola de EC2 → *Session Manager* → `cd /home/ec2-user/moderniza-aws && sudo docker compose -f compose.aws.yml logs --tail 50`.

## 4. Problemas frecuentes (vistos en el ensayo)

| Síntoma | Causa | Solución |
|---|---|---|
| `La sintaxis del comando no es correcta` o `mkdir -p` falla | Estáis en CMD, no en Git Bash | Abrid Git Bash |
| `not a git repository` | Git Bash está en otra carpeta | `cd /c/ruta/a/vuestro/repositorio` |
| `Unable to locate credentials` / `Unable to parse config file` | Credenciales no guardadas o con más de 4 líneas | Repetid el paso de credenciales del apartado 0 |
| `ExpiredToken` | Ha caducado la sesión del Learner Lab | Copiad de nuevo *AWS Details* |
| `ParameterNotFound` con rutas `/aws/...` o `/moderniza/...` | Git Bash convierte las rutas que empiezan por `/` | El script ya usa `MSYS_NO_PATHCONV=1`; si lanzáis órdenes a mano, anteponedlo |
| `Unknown MySQL server host 'db'` dentro del contenedor `db` | El `docker-compose.yml` de Attendize define `MYSQL_HOST=db` | El script ya usa `-h127.0.0.1` |
| `port is already allocated` (3306) | Otro MySQL o contenedor ocupa el puerto | Paradlo y `docker compose up -d` |
| La copia ocupa 0 bytes | La base local no estaba arrancada | `docker compose up -d` y repetid `copia` |
| `getaddrinfo for db failed` o la web local no responde | Red de Docker en mal estado | `docker compose up -d --force-recreate` (los datos están en el volumen y se conservan; **nunca** `down -v`) |
| La web de AWS no responde tras reiniciar el laboratorio | EC2 tiene otra IP pública | Repetid `b5` (nuevo `APP_URL`) y `b7` |
| Login: *El correo o la contraseña no son correctos* | Usuario o contraseña distintos de los de vuestros datos | Usad los organizadores de vuestra base local (se migran tal cual) |

## 5. Reglas

- No subáis a GitHub credenciales, contraseñas, `.env.production`, volcados ni `~/copias-moderniza`.
- Cread recursos solo en `us-east-1`, con los tipos del script, y retiradlos con `b10` cuando se indique.
- Si cambiáis el código después de `tarea-05-rc1`, cread `tarea-05-rc2` (cambiad la etiqueta en `version` y `b1`) y explicad el motivo.
- **Nunca** ejecutéis `migrate:fresh`, `migrate:refresh`, `db:wipe` ni `docker compose down -v`.

## 6. Documentación que entregáis (`docs/tarea-05/`)

| Archivo | Contenido |
|---|---|
| `01-inventario-plan-migracion.md` | Tablas y archivos: migrar, transformar, regenerar, archivar o excluir; orden; riesgos (MySQL 5.7 local frente a MySQL 8 en RDS); cancelación |
| `02-version-candidata.md` | Etiqueta, commit, identificador de la imagen y *digest* de ECR |
| `03-despliegue-aws.md` | Diagrama propio, recursos, red, grupos, secretos, pasos ejecutados y resultado |
| `04-validacion-datos.md` | Validación de origen y destino, hash, diferencias e incidencias |
| `05-pruebas.md` | Humo, funciones de las Tareas 3 y 4, permisos, errores, HTTPS, puertos y regresión |
| `06-recuperacion-vuelta-atras.md` | Instantánea, restauración en otra instancia, tiempos y ensayo de vuelta atrás con su criterio |
| `07-operacion-retirada.md` | Arranque, parada, registros, diagnóstico y retirada de recursos |
