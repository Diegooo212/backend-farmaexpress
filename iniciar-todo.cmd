@echo off
REM Levanta FarmaExpress completo en este PC (doble clic) y comprueba que todo responda.
REM   MySQL, RabbitMQ (2 nodos), Kafka (3 ZooKeeper + 3 brokers), Kafka UI, los 9 microservicios y el frontend.
setlocal
cd /d "%~dp0"
set "PATH=%PATH%;%LOCALAPPDATA%\Programs\DockerDesktop\resources\bin;%ProgramFiles%\Docker\Docker\resources\bin"

docker info >nul 2>&1
if not errorlevel 1 goto levantar
echo Abriendo Docker Desktop...
if exist "%LOCALAPPDATA%\Programs\DockerDesktop\Docker Desktop.exe" start "" "%LOCALAPPDATA%\Programs\DockerDesktop\Docker Desktop.exe"
if exist "%ProgramFiles%\Docker\Docker\Docker Desktop.exe" start "" "%ProgramFiles%\Docker\Docker\Docker Desktop.exe"
set /a intentos=0
:esperar_docker
set /a intentos+=1
if %intentos% gtr 60 (
  echo Docker no arranco. Abrelo a mano y vuelve a ejecutar este archivo.
  pause
  exit /b 1
)
ping -n 4 127.0.0.1 >nul
docker info >nul 2>&1
if errorlevel 1 goto esperar_docker

:levantar
if not exist .env (
  echo Falta el archivo .env: copia docker.env.example como .env y completa los IDs de Entra ID.
  pause
  exit /b 1
)
echo Levantando el backend (2 a 3 minutos; la primera vez compila y tarda mas)...
docker compose up -d --wait --wait-timeout 420
if errorlevel 1 (
  echo Algun servicio tardo mas de lo normal: se intenta de nuevo...
  docker compose up -d --wait --wait-timeout 420
)
REM kafka-init termina apenas crea los topicos y segun la version de Docker eso cuenta como error:
REM lo que decide es si los 9 microservicios responden.
set "MAL="
for %%S in (bff catalog prescriptions notifications payments inventory rabbit-admin kafka-admin analytics) do (
  docker inspect -f "{{.State.Health.Status}}" farmaexpress-%%S 2>nul | findstr /b healthy >nul || call set "MAL=%%MAL%% %%S"
)

for %%F in (..\FRONTEND ..\frontend-farmaexpress) do if exist "%%F\docker-compose.yml" (
  echo Levantando el frontend...
  docker compose -f "%%F\docker-compose.yml" --project-directory "%%F" up -d
)

echo.
if defined MAL (
  echo  ATENCION, no responden:%MAL%
  echo  Mira el motivo con:  docker logs farmaexpress-NOMBRE
) else (
  echo  TODO LISTO
)
echo.
echo  Tienda y panel ....... http://localhost:5173
echo  Consola RabbitMQ ..... http://localhost:15672   (farmaexpress / farmaexpress)
echo  Kafka UI ............. http://localhost:8090
echo.
if not defined MAL start "" http://localhost:5173
pause
