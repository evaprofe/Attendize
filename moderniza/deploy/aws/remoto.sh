#!/bin/bash
# =============================================================================
# Pasos de la Tarea 5 que se ejecutan DENTRO de la instancia EC2.
# No se lanza a mano: lo envía tarea5.sh con Session Manager (como root).
# Lee los secretos de Parameter Store con el rol de la instancia: no contiene ninguno.
# Uso interno: bash remoto.sh <alumno> <bucket> <paso> [argumentos]
# =============================================================================
set -euo pipefail
R=us-east-1; A=$1; B=$2; paso=$3; shift 3
P=/moderniza/$A; cd /home/ec2-user/moderniza-aws
param() { aws ssm get-parameter --region $R --with-decryption --name "$1" --query Parameter.Value --output text; }
dc() { docker compose -f compose.aws.yml "$@"; }

case "$paso" in
  importar)
    aws s3 cp --quiet s3://$B/attendize-copia.sql . && aws s3 cp --quiet s3://$B/attendize-copia.sql.sha256 .
    sha256sum -c attendize-copia.sql.sha256
    export MYSQL_PWD="$(param $P/admin/MASTER_PASSWORD)"
    H="$(param $P/prod/DB_HOST)"; M="docker run --rm -i -e MYSQL_PWD mysql:8.0 mysql -h $H -u admin"
    docker pull -q mysql:8.0 >/dev/null
    # El usuario de la APLICACIÓN (mínimo privilegio); su contraseña viene de Parameter Store
    sed "s/CAMBIAR_CONTRASEÑA/$(param $P/prod/DB_PASSWORD)/" sql/crear-usuario-app.sql | $M
    echo "Usuario moderniza_app creado"
    # T5-8: importa attendize-copia.sql en la base attendize de RDS con el usuario MAESTRO
    #   (el volcado necesita permisos que moderniza_app no tiene) y mide cuánto tarda.
    # TODO T5-8
    echo "Falta completar TODO T5-8"; exit 1
    $M attendize < sql/validar-migracion.sql > validacion-destino.txt
    aws s3 cp --quiet validacion-destino.txt s3://$B/
    $M -N -e "SELECT CONCAT('Versión de RDS: ', VERSION())"
    unset MYSQL_PWD; rm -f attendize-copia.sql
    ;;
  desplegar)
    IMG=$1; DOM=$2
    sh generar-env.sh $A $R
    aws ecr get-login-password --region $R | docker login --username AWS --password-stdin ${IMG%%/*} >/dev/null
    export MODERNIZA_IMAGE=$IMG SITE_DOMAIN=$DOM
    dc pull -q && dc up -d
    for i in $(seq 1 30); do dc exec -T moderniza curl -fs http://localhost/up >/dev/null 2>&1 && break; sleep 4; done
    dc ps --format "table {{.Service}}\t{{.Image}}\t{{.Status}}"
    echo "--- migraciones (una vez y desde un único punto):"; dc exec -T moderniza php artisan migrate --force
    echo "--- escritura en RDS con el usuario de la aplicación:"
    dc exec -T moderniza php artisan tinker --execute='$e=DB::table("events")->find(1); $id=DB::table("event_sessions")->insertGetId(["account_id"=>$e->account_id,"event_id"=>1,"title"=>"Prueba despliegue","starts_at"=>"2027-01-01 08:00:00","ends_at"=>"2027-01-01 08:30:00","room"=>"Sala prueba","capacity"=>10,"is_published"=>0,"created_at"=>now(),"updated_at"=>now()]); echo "  sesión $id escrita como ".DB::selectOne("select current_user() u")->u.PHP_EOL; DB::table("event_sessions")->delete($id); echo "  sesión $id borrada".PHP_EOL;'
    echo "--- certificado HTTPS:"; dc logs caddy 2>&1 | grep -o '"msg":"certificate obtained successfully"[^}]*' | tail -1 || echo "  (aún no)"
    ;;
  restaurada)
    EP=$1; IMG=$2
    export MYSQL_PWD="$(param $P/admin/MASTER_PASSWORD)"
    docker run --rm -i -e MYSQL_PWD mysql:8.0 mysql -h $EP -u admin attendize < sql/validar-migracion.sql > validacion-restaurada.txt
    unset MYSQL_PWD
    aws s3 cp --quiet validacion-restaurada.txt s3://$B/
    docker rm -f comprobar-restaurada >/dev/null 2>&1 || true
    docker run -d --name comprobar-restaurada --env-file .env.production -e DB_HOST=$EP -e APP_URL=http://127.0.0.1:8081 -p 127.0.0.1:8081:80 $IMG >/dev/null
    for i in $(seq 1 30); do curl -fs http://127.0.0.1:8081/up >/dev/null 2>&1 && break; sleep 3; done
    echo "--- aplicación contra la base restaurada (solo en 127.0.0.1:8081 de EC2):"
    echo "  /up -> $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8081/up)"
    echo "  API evento 1 -> $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8081/api/events/1/sessions)"
    docker exec comprobar-restaurada php artisan tinker --execute='$e=DB::table("events")->find(1); $id=DB::table("event_sessions")->insertGetId(["account_id"=>$e->account_id,"event_id"=>1,"title"=>"Prueba restauración","starts_at"=>"2027-01-01 08:00:00","ends_at"=>"2027-01-01 08:30:00","room"=>"Sala prueba","capacity"=>10,"is_published"=>0,"created_at"=>now(),"updated_at"=>now()]); echo "  sesión $id escrita y ".(DB::table("event_sessions")->delete($id)?"borrada":"NO borrada").PHP_EOL;'
    docker rm -f comprobar-restaurada >/dev/null
    ;;
  imagen)
    IMG=$1; DOM=$2
    aws ecr get-login-password --region $R | docker login --username AWS --password-stdin ${IMG%%/*} >/dev/null
    export MODERNIZA_IMAGE=$IMG SITE_DOMAIN=$DOM
    t0=$(date +%s); dc up -d moderniza
    for i in $(seq 1 40); do dc exec -T moderniza curl -fs http://localhost/up >/dev/null 2>&1 && break; sleep 3; done
    echo "  cambio de imagen en $(( $(date +%s)-t0 )) s"
    dc ps --format "table {{.Service}}\t{{.Image}}\t{{.Status}}"
    ;;
  retirar)
    dc down && echo "Contenedores eliminados en EC2"
    ;;
esac
