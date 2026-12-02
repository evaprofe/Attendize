#!/usr/bin/env bash
# =============================================================================
# Tarea 5 · Migración y despliegue de Moderniza en AWS (Learner Lab)
#
# Se ejecuta en GIT BASH (Windows) o en una terminal de Linux/macOS, SIEMPRE desde
# la raíz del repositorio:      bash moderniza/deploy/aws/tarea5.sh <paso>
#
# Pasos (en este orden):
#   inicio <alumno>  guarda tu identificador (minúsculas y números, p. ej. anagarcia)
#   validar          validación del origen con sql/validar-migracion.sql
#   copia            copia de seguridad de la base local con su hash SHA-256
#   version          etiqueta tarea-05-rc1 e imagen de producción
#   b0  conexión     comprueba las credenciales del Learner Lab (no crea nada)
#   b1  ecr          sube la imagen a Amazon ECR
#   b2  red          grupos de seguridad
#   b3  rds          base de datos RDS MySQL privada (~10 min)
#   b4  ec2          servidor EC2 con Docker (~4 min)
#   b5  secretos     Parameter Store
#   b6  migracion    copia -> RDS y validación del destino
#   b7  despliegue   arranque en EC2 y pruebas de humo
#   b8  recuperacion instantánea de RDS y restauración en otra instancia (~20 min)
#   b9  vueltaatras  cambio a tarea-04-entrega y regreso a tarea-05-rc1
#   b10 retirada     BORRA todos los recursos (irreversible)
#   estado           resumen de lo que hay creado
#
# Todo lo que se muestra queda también en ~/copias-moderniza/tarea5.log (FUERA del
# repositorio). Los secretos se generan aquí, se guardan en ~/copias-moderniza y en
# Parameter Store, y NUNCA se muestran ni se suben a GitHub.
# =============================================================================
export MSYS_NO_PATHCONV=1          # Git Bash: no convertir /moderniza/... en rutas de Windows
R=us-east-1
C=~/copias-moderniza
AWSDIR=moderniza/deploy/aws
mkdir -p $C
[ -d $AWSDIR ] || { echo "ERROR: ejecuta el script desde la raíz del repositorio"; exit 1; }
win() { if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
paso="${1:-}"

if [ "$paso" = "inicio" ]; then
  echo "${2:?Uso: bash $AWSDIR/tarea5.sh inicio <alumno>}" | tr -dc 'a-z0-9' > $C/alumno.txt
  echo "Identificador guardado: $(cat $C/alumno.txt)"; exit 0
fi
A=$(cat $C/alumno.txt 2>/dev/null); [ -n "$A" ] || { echo "Primero: bash $AWSDIR/tarea5.sh inicio <alumno>"; exit 1; }
P=/moderniza/$A
LOG=$C/tarea5.log

cuenta()  { aws sts get-caller-identity --query Account --output text --region $R 2>/dev/null || { echo "ERROR: credenciales caducadas o mal copiadas (AWS Details -> ~/.aws/credentials)" >&2; return 1; }; }
sgid()    { aws ec2 describe-security-groups --region $R --filters Name=group-name,Values=$1 --query "SecurityGroups[0].GroupId" --output text; }
ec2id()   { aws ec2 describe-instances --region $R --filters Name=tag:Name,Values=moderniza-$A Name=instance-state-name,Values=pending,running --query "Reservations[0].Instances[0].InstanceId" --output text; }
rdsep()   { aws rds describe-db-instances --region $R --db-instance-identifier $1 --query "DBInstances[0].Endpoint.Address" --output text; }
dominio() { echo "$(aws ec2 describe-instances --region $R --instance-ids $1 --query "Reservations[0].Instances[0].PublicIpAddress" --output text | tr . -).sslip.io"; }
reloj()   { echo "$1: $(date +%T)"; }
web()     { curl -s -o /dev/null -w '%{http_code}' "$1"; }

# Ejecuta un paso de remoto.sh en EC2 con Session Manager (sin SSH ni puerto 22)
ssmrun() {
  local B=$1; shift
  aws s3 cp --quiet $AWSDIR/remoto.sh s3://$B/remoto.sh --region $R || return 1
  local CID; CID=$(aws ssm send-command --region $R --instance-ids $ID --document-name AWS-RunShellScript --timeout-seconds 1200 \
    --parameters "commands=[\"aws s3 cp --quiet s3://$B/remoto.sh /tmp/remoto.sh --region $R && bash /tmp/remoto.sh $A $B $*\"]" \
    --query Command.CommandId --output text) || return 1
  local E=InProgress; for i in $(seq 1 240); do sleep 5
    E=$(aws ssm get-command-invocation --region $R --command-id $CID --instance-id $ID --query Status --output text 2>/dev/null)
    case "$E" in Success|Failed|Cancelled|TimedOut) break;; esac; done
  aws ssm get-command-invocation --region $R --command-id $CID --instance-id $ID --query StandardOutputContent --output text
  [ "$E" = "Success" ] || { echo "--- errores en EC2 ($E):"; aws ssm get-command-invocation --region $R --command-id $CID --instance-id $ID --query StandardErrorContent --output text | grep -vi warning | tail -15; return 1; }
}

{
echo "===== $paso · $(date '+%F %T') · alumno $A · rama $(git branch --show-current)"
inicio=$(date +%s)
case "$paso" in

validar)
  docker compose exec -T db mysqladmin -h127.0.0.1 -uroot -pyes ping || { echo "ERROR: la base local no responde (docker compose up -d)"; exit 1; }
  docker compose exec -T db mysql -h127.0.0.1 -uroot -pyes attendize < $AWSDIR/sql/validar-migracion.sql > $C/validacion-origen.txt || exit 1
  cat $C/validacion-origen.txt
  ;;

copia)
  docker compose exec -T db mysqladmin -h127.0.0.1 -uroot -pyes ping || { echo "ERROR: la base local no responde"; exit 1; }
  reloj "Parada de Attendize y Moderniza (sin escrituras)"; docker compose stop web worker moderniza
  docker compose exec -T db mysqldump -h127.0.0.1 -uroot -pyes --single-transaction --routines --triggers \
    --default-character-set=utf8mb4 attendize > $C/attendize-copia.sql
  docker compose start web worker moderniza; reloj "Servicios arrancados"
  [ -s $C/attendize-copia.sql ] || { echo "ERROR: la copia está vacía"; exit 1; }
  (cd $C && sha256sum attendize-copia.sql > attendize-copia.sql.sha256 && cat attendize-copia.sql.sha256)
  ls -l $C/attendize-copia.sql
  ;;

version)
  [ -z "$(git status --porcelain)" ] || { echo "ERROR: hay cambios sin commit"; git status --short; exit 1; }
  git rev-parse -q --verify refs/tags/tarea-05-rc1 >/dev/null || git tag tarea-05-rc1
  git push origin tarea-05-rc1 || exit 1
  COMMIT=$(git rev-parse --short tarea-05-rc1^{commit}); echo "tarea-05-rc1 = commit $COMMIT"
  (cd moderniza && docker build -q -f deploy/aws/Dockerfile -t moderniza:tarea-05-rc1 -t moderniza:$COMMIT .) || exit 1
  docker image inspect moderniza:tarea-05-rc1 --format 'Imagen {{.Id}} · {{.Size}} bytes'
  ;;

b0|conexion)
  aws --version || { echo "ERROR: falta AWS CLI o ~/.aws/credentials tiene un formato incorrecto"; exit 1; }
  aws sts get-caller-identity --region $R --query "{Cuenta:Account}" --output table || { echo "ERROR: credenciales no válidas o caducadas"; exit 1; }
  echo "--- recursos de moderniza-$A que ya existen:"
  aws ec2 describe-instances --region $R --filters Name=tag:Name,Values=moderniza-$A --query "Reservations[].Instances[].[InstanceId,State.Name]" --output text
  aws rds describe-db-instances --region $R --query "DBInstances[?starts_with(DBInstanceIdentifier,'moderniza-$A')].[DBInstanceIdentifier,DBInstanceStatus]" --output text
  ;;

b1|ecr)
  CUENTA=$(cuenta) || exit 1; REG=$CUENTA.dkr.ecr.$R.amazonaws.com; IMG=$REG/moderniza-$A
  docker image inspect moderniza:tarea-05-rc1 >/dev/null 2>&1 || { echo "ERROR: falta la imagen (paso version)"; exit 1; }
  COMMIT=$(git rev-parse --short tarea-05-rc1^{commit})
  aws ecr describe-repositories --region $R --repository-names moderniza-$A >/dev/null 2>&1 || \
    aws ecr create-repository --region $R --repository-name moderniza-$A --image-scanning-configuration scanOnPush=true \
      --tags Key=proyecto,Value=moderniza Key=alumno,Value=$A --query repository.repositoryUri --output text || exit 1
  aws ecr get-login-password --region $R | docker login --username AWS --password-stdin $REG || exit 1
  for t in tarea-05-rc1 $COMMIT; do docker tag moderniza:tarea-05-rc1 $IMG:$t && docker push -q $IMG:$t || exit 1; done
  aws ecr describe-images --region $R --repository-name moderniza-$A --query "imageDetails[?imageTags!=null].[join(',',imageTags),imageDigest]" --output table
  ;;

b2|red)
  VPC=$(aws ec2 describe-vpcs --region $R --filters Name=isDefault,Values=true --query "Vpcs[0].VpcId" --output text) || exit 1
  EC2SG=$(sgid moderniza-ec2-sg)
  if [ "$EC2SG" = "None" ]; then
    EC2SG=$(aws ec2 create-security-group --region $R --vpc-id $VPC --group-name moderniza-ec2-sg --description "Moderniza EC2 HTTP y HTTPS" --query GroupId --output text) || exit 1
    aws ec2 authorize-security-group-ingress --region $R --group-id $EC2SG --ip-permissions \
      IpProtocol=tcp,FromPort=80,ToPort=80,IpRanges='[{CidrIp=0.0.0.0/0}]' IpProtocol=tcp,FromPort=443,ToPort=443,IpRanges='[{CidrIp=0.0.0.0/0}]' >/dev/null || exit 1
  fi
  RDSSG=$(sgid moderniza-rds-sg)
  if [ "$RDSSG" = "None" ]; then
    RDSSG=$(aws ec2 create-security-group --region $R --vpc-id $VPC --group-name moderniza-rds-sg --description "Moderniza RDS solo desde EC2" --query GroupId --output text) || exit 1
  fi
  if [ -z "$(aws ec2 describe-security-groups --region $R --group-ids $RDSSG --query "SecurityGroups[0].IpPermissions[?FromPort==\`3306\`]" --output text)" ]; then
    # T5-4: permite el puerto 3306 en moderniza-rds-sg SOLO desde el grupo moderniza-ec2-sg
    #   (nunca desde 0.0.0.0/0). Pista: aws ec2 authorize-security-group-ingress ... --source-group
    # TODO T5-4
    echo "Falta completar TODO T5-4"; exit 1
  fi
  aws ec2 describe-security-groups --region $R --group-ids $EC2SG $RDSSG \
    --query "SecurityGroups[].{Grupo:GroupName,Puertos:IpPermissions[].FromPort,Origen:IpPermissions[].[IpRanges[].CidrIp,UserIdGroupPairs[].GroupId][][]}" --output json
  ;;

b3|rds)
  RDSSG=$(sgid moderniza-rds-sg); [ "$RDSSG" = "None" ] && { echo "ERROR: falta el paso b2"; exit 1; }
  if ! aws rds describe-db-instances --region $R --db-instance-identifier moderniza-$A >/dev/null 2>&1; then
    ( umask 077; [ -f $C/rds-maestra.txt ] || head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20 > $C/rds-maestra.txt )
    echo "Contraseña maestra generada en ~/copias-moderniza/rds-maestra.txt (no se muestra)"
    # T5-5: crea la instancia RDS moderniza-$A: motor mysql, clase db.t3.micro, 20 GB, base inicial
    #   attendize, usuario maestro admin con la contraseña de $C/rds-maestra.txt, SIN acceso
    #   público, en el grupo $RDSSG, con copias automáticas (1 día) y etiquetas proyecto y alumno.
    # TODO T5-5
    echo "Falta completar TODO T5-5"; exit 1
  fi
  echo "Esperando a que RDS esté disponible (unos 10 minutos)..."
  aws rds wait db-instance-available --region $R --db-instance-identifier moderniza-$A || exit 1
  aws rds describe-db-instances --region $R --db-instance-identifier moderniza-$A \
    --query "DBInstances[0].{Estado:DBInstanceStatus,Motor:EngineVersion,Endpoint:Endpoint.Address,Publica:PubliclyAccessible,Copias:BackupRetentionPeriod}" --output table
  ;;

b4|ec2)
  EC2SG=$(sgid moderniza-ec2-sg); [ "$EC2SG" = "None" ] && { echo "ERROR: falta el paso b2"; exit 1; }
  ID=$(ec2id)
  if [ "$ID" = "None" ]; then
    AMI=$(aws ssm get-parameter --region $R --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 --query Parameter.Value --output text) || exit 1
    UD=$(mktemp)
    { cat $AWSDIR/instalar-ec2.sh
      echo 'mkdir -p /home/ec2-user/moderniza-aws'
      echo "echo '$(cd $AWSDIR && tar czf - compose.aws.yml Caddyfile generar-env.sh .env.production.example sql | base64 -w0)' | base64 -d | tar xz -C /home/ec2-user/moderniza-aws"
      echo 'chown -R ec2-user:ec2-user /home/ec2-user/moderniza-aws'
    } > $UD
    ID=$(aws ec2 run-instances --region $R --image-id $AMI --instance-type t3.small \
      --iam-instance-profile Name=LabInstanceProfile --security-group-ids $EC2SG \
      --user-data "file://$(win $UD)" --metadata-options HttpTokens=required \
      --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=moderniza-$A},{Key=proyecto,Value=moderniza},{Key=alumno,Value=$A}]" \
      --query "Instances[0].InstanceId" --output text) || exit 1
    rm -f $UD; echo "Instancia creada: $ID"
  fi
  echo "Esperando a que arranque (2-4 minutos)..."
  aws ec2 wait instance-status-ok --region $R --instance-ids $ID || exit 1
  for i in $(seq 1 12); do E=$(aws ssm describe-instance-information --region $R --filters Key=InstanceIds,Values=$ID --query "InstanceInformationList[0].PingStatus" --output text); [ "$E" = "Online" ] && break; sleep 10; done
  echo "EC2 $ID · dominio $(dominio $ID) · Session Manager: $E"
  ;;

b5|secretos)
  ID=$(ec2id); [ "$ID" = "None" ] && { echo "ERROR: falta el paso b4"; exit 1; }
  DOM=$(dominio $ID); EP=$(rdsep moderniza-$A)
  ( umask 077; [ -f $C/rds-app.txt ] || head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20 > $C/rds-app.txt )
  KEY=$(docker run --rm --entrypoint php moderniza:tarea-05-rc1 artisan key:generate --show | tr -d '\r') || exit 1
  put() { aws ssm put-parameter --region $R --overwrite --name "$1" --type "$2" --value "$3" >/dev/null && echo "  $1 ($2)"; }
  # T5-6: guarda en Parameter Store los 6 parámetros. Los SECRETOS (APP_KEY, DB_PASSWORD y la
  #   contraseña maestra) como SecureString; el resto como String. Usa la función put.
  # TODO T5-6
  echo "Falta completar TODO T5-6"; exit 1
  unset KEY
  ;;

b6|migracion)
  CUENTA=$(cuenta) || exit 1; B=moderniza-$A-$CUENTA; ID=$(ec2id)
  aws s3api head-bucket --bucket $B --region $R 2>/dev/null || { aws s3api create-bucket --bucket $B --region $R >/dev/null && \
    aws s3api put-public-access-block --bucket $B --region $R --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true && echo "Bucket privado $B"; } || exit 1
  (cd $C && sha256sum -c attendize-copia.sql.sha256) || exit 1
  for f in attendize-copia.sql attendize-copia.sql.sha256; do aws s3 cp --quiet "$(win $C/$f)" s3://$B/ --region $R || exit 1; done
  ssmrun $B importar || exit 1
  aws s3 cp --quiet s3://$B/validacion-destino.txt "$(win $C/validacion-destino.txt)" --region $R || exit 1
  echo "--- diff origen / destino:"
  diff --strip-trailing-cr $C/validacion-origen.txt $C/validacion-destino.txt && echo "Sin diferencias"
  ;;

b7|despliegue)
  CUENTA=$(cuenta) || exit 1; B=moderniza-$A-$CUENTA; ID=$(ec2id); DOM=$(dominio $ID); EP=$(rdsep moderniza-$A)
  ssmrun $B desplegar $CUENTA.dkr.ecr.$R.amazonaws.com/moderniza-$A:tarea-05-rc1 $DOM || exit 1
  echo "--- pruebas de humo desde tu ordenador:"
  for i in $(seq 1 12); do c=$(web https://$DOM/up); [ "$c" = "200" ] && break; sleep 5; done
  echo "  https://$DOM/up -> $c"
  echo "  http://$DOM/ -> $(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' http://$DOM/)"
  echo "  /login -> $(web https://$DOM/login)"
  echo "  programa público evento 1 -> $(web https://$DOM/eventos/1/programa)"
  echo "  API evento publicado (1) -> $(web https://$DOM/api/events/1/sessions)"
  echo "  API evento NO publicado (2) -> $(web https://$DOM/api/events/2/sessions)"
  echo "  RDS 3306 desde Internet -> $(curl -s --connect-timeout 5 telnet://$EP:3306 </dev/null >/dev/null 2>&1 && echo 'ABIERTO (revisa b2)' || echo 'cerrado')"
  echo "Abre https://$DOM/login e inicia sesión con un organizador de tus datos."
  ;;

b8|recuperacion)
  CUENTA=$(cuenta) || exit 1; B=moderniza-$A-$CUENTA; ID=$(ec2id); IMG=$CUENTA.dkr.ecr.$R.amazonaws.com/moderniza-$A
  SNAP=moderniza-$A-tarea05-rc1-$(date +%Y%m%d%H%M); REST=moderniza-$A-restore; RDSSG=$(sgid moderniza-rds-sg)
  reloj "Instantánea $SNAP (inicio)"
  aws rds create-db-snapshot --region $R --db-instance-identifier moderniza-$A --db-snapshot-identifier $SNAP --tags Key=proyecto,Value=moderniza Key=alumno,Value=$A >/dev/null || exit 1
  aws rds wait db-snapshot-available --region $R --db-snapshot-identifier $SNAP || exit 1
  reloj "Instantánea disponible"
  t0=$(date +%s); reloj "Restauración en $REST (inicio)"
  # T5-7: restaura la instantánea $SNAP en OTRA instancia ($REST), nunca sobre la original:
  #   db.t3.micro, sin acceso público y en el grupo $RDSSG.
  # TODO T5-7
  echo "Falta completar TODO T5-7"; exit 1
  echo "Mientras se restaura: imagen de la versión anterior (tarea-04-entrega) para la vuelta atrás"
  T4=../t4-imagen-tarea5; git worktree add -f $T4 tarea-04-entrega >/dev/null 2>&1
  cp -r moderniza/deploy $T4/moderniza/ && cp moderniza/.dockerignore $T4/moderniza/
  aws ecr get-login-password --region $R | docker login --username AWS --password-stdin ${IMG%%/*} >/dev/null
  (cd $T4/moderniza && docker build -q -f deploy/aws/Dockerfile -t $IMG:tarea-04-entrega .) && docker push -q $IMG:tarea-04-entrega && echo "Imagen tarea-04-entrega en ECR"
  git worktree remove --force $T4
  aws rds wait db-instance-available --region $R --db-instance-identifier $REST || exit 1
  reloj "Restauración disponible"; echo "Tiempo de restauración: $(( $(date +%s)-t0 )) s"
  ssmrun $B restaurada $(rdsep $REST) $IMG:tarea-05-rc1 || exit 1
  aws s3 cp --quiet s3://$B/validacion-restaurada.txt "$(win $C/validacion-restaurada.txt)" --region $R
  echo "--- diff destino / restaurada:"
  diff --strip-trailing-cr $C/validacion-destino.txt $C/validacion-restaurada.txt && echo "Sin diferencias"
  ;;

b9|vueltaatras)
  CUENTA=$(cuenta) || exit 1; B=moderniza-$A-$CUENTA; ID=$(ec2id); DOM=$(dominio $ID); IMG=$CUENTA.dkr.ecr.$R.amazonaws.com/moderniza-$A
  echo "Criterio: error crítico, pérdida de datos, fallo general de acceso o exposición de información."
  for v in tarea-04-entrega tarea-05-rc1; do
    reloj "Cambio a $v"; ssmrun $B imagen $IMG:$v $DOM || exit 1
    for u in up api/events/1/sessions api/events/2/sessions; do echo "  $v https://$DOM/$u -> $(web https://$DOM/$u)"; done
  done
  ;;

b10|retirada)
  echo "Vas a BORRAR todos los recursos de moderniza-$A (EC2, RDS, instantáneas, ECR, parámetros, S3, grupos)."
  read -r -p "Escribe BORRAR para continuar: " ok </dev/tty; [ "$ok" = "BORRAR" ] || { echo "Cancelado"; exit 1; }
  CUENTA=$(cuenta) || exit 1; B=moderniza-$A-$CUENTA; ID=$(ec2id)
  [ "$ID" != "None" ] && { ssmrun $B retirar; aws ec2 terminate-instances --region $R --instance-ids $ID >/dev/null && echo "EC2 $ID terminando"; }
  for db in moderniza-$A-restore moderniza-$A; do aws rds delete-db-instance --region $R --db-instance-identifier $db --skip-final-snapshot >/dev/null 2>&1 && echo "RDS $db borrándose"; done
  for s in $(aws rds describe-db-snapshots --region $R --snapshot-type manual --query "DBSnapshots[?starts_with(DBSnapshotIdentifier,'moderniza-$A')].DBSnapshotIdentifier" --output text); do aws rds delete-db-snapshot --region $R --db-snapshot-identifier $s >/dev/null && echo "Instantánea $s borrada"; done
  aws ecr delete-repository --region $R --repository-name moderniza-$A --force >/dev/null 2>&1 && echo "ECR borrado"
  aws ssm delete-parameters --region $R --names $P/prod/APP_KEY $P/prod/APP_URL $P/prod/DB_HOST $P/prod/DB_USERNAME $P/prod/DB_PASSWORD $P/admin/MASTER_PASSWORD >/dev/null && echo "Parámetros borrados"
  aws s3 rm s3://$B --recursive --quiet 2>/dev/null; aws s3api delete-bucket --bucket $B --region $R 2>/dev/null && echo "Bucket borrado"
  echo "Esperando a EC2 y RDS para borrar los grupos de seguridad (5-10 min)..."
  [ "$ID" != "None" ] && aws ec2 wait instance-terminated --region $R --instance-ids $ID
  for db in moderniza-$A-restore moderniza-$A; do aws rds wait db-instance-deleted --region $R --db-instance-identifier $db 2>/dev/null; done
  for g in moderniza-rds-sg moderniza-ec2-sg; do G=$(sgid $g); [ "$G" != "None" ] && aws ec2 delete-security-group --region $R --group-id $G && echo "Grupo $g borrado"; done
  ;;

estado)
  aws ec2 describe-instances --region $R --filters Name=tag:alumno,Values=$A --query "Reservations[].Instances[].[InstanceId,State.Name]" --output text
  aws rds describe-db-instances --region $R --query "DBInstances[?starts_with(DBInstanceIdentifier,'moderniza-$A')].[DBInstanceIdentifier,DBInstanceStatus]" --output text
  ;;

*) sed -n '2,26p' "$0"; exit 1;;
esac
echo "Duración: $(( $(date +%s) - inicio )) s"
} 2>&1 | grep -a --line-buffered -v "attribute \`version\` is obsolete" | tee -a $LOG
