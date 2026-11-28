# Anaquel

**Tu librería, en orden.** Un sistema de gestión de librerías en español: punto de venta, inventario, catálogo, compras, consignaciones, apartados, precios, informes y API para agentes.

[Abrir la demo pública](https://www.anaquel.xyz)

## Documentación para tu librería y tu agente

Empieza por el [manual de instalación y operación](docs/README.md). Las guías están en inglés para lectores de cualquier país y conservan los nombres de la interfaz en español.

- [Configurar un agente: primeros pasos y encargos listos para copiar](docs/agents.md)
- [Desplegar con Railway + Neon, dominio, credenciales y respaldos](docs/deployment.md)
- [Lectores de códigos, impresoras y terminales de pago](docs/hardware.md)
- [Adaptar moneda, impuestos, idioma y fechas para otro país](docs/international.md)
- [México: SAT/CFDI, entorno de pruebas y límites actuales](docs/mexico-sat.md)
- [Extraer y migrar catálogo e históricos desde Geslib u otro sistema](docs/migration.md)

El código actual tiene supuestos de México (MXN, interfaz en español y parte de las fechas). No ofrece todavía configuración fiscal universal ni un importador completo de históricos para cualquier sistema. Las guías distinguen las funciones disponibles de las adaptaciones necesarias. Los agentes deben leer [AGENTS.md](AGENTS.md).

## Probar la demo

Requiere Ruby 3.4 o posterior y Bundler.

```sh
bundle install
bundle exec ruby bin/demo.rb
```

Abre <http://127.0.0.1:9292> y elige Gerencia, Caja, Almacén o Contabilidad. No necesitas crear una cuenta ni configurar una base de datos.

Cada navegador recibe un espacio temporal independiente con 48 libros ficticios, 180 ventas de los últimos 30 días, apartados, consignaciones, pedidos, una recepción parcial, una promoción y solicitudes de factura. **Reiniciar mi demo** elimina únicamente ese espacio. Los espacios se renuevan con la actividad, vencen tras 24 horas sin uso y tienen una duración máxima de 7 días. Con `ANAQUEL_DEMO_DATA_DIR` en un volumen persistente sobreviven a reinicios y despliegues; sin esa opción se eliminan al reiniciar el servidor. No introduzcas datos reales en la demo.

La facturación individual permite generar, descargar e imprimir comprobantes de simulación. Los XML usan `urn:anaquel:demo`: **no son CFDI, no tienen validez fiscal y no se envían al SAT ni a un PAC**. El timbrado real, las cancelaciones ante un proveedor, las facturas globales firmadas y los archivos históricos de otra instalación requieren una integración y datos propios; no se representan como operaciones reales en la demo.

## Funciones

| Área | Operaciones |
| --- | --- |
| Caja | Apertura y cierre de turno, efectivo, tarjeta simulada, pago mixto, tickets, devoluciones y movimientos de efectivo |
| Inventario | Altas, búsqueda, recepciones, ajustes, conteos, traslados e importación de archivos |
| Catálogo y precios | Autores, editoriales, categorías, áreas de negocio, precios y promociones |
| Compras | Reposición, borradores, aprobación, recepción parcial y devolución a proveedor |
| Consignación | Lotes, existencias, ventas y liquidaciones |
| Apartados | Reserva, vencimiento, liberación y entrega |
| Informes | Ventas, caja, margen, valoración, antigüedad, rotación y exportación CSV |
| Facturación | Solicitudes y revisión; simulación individual en la demo; adaptadores de ensayo fiscal en el código |
| Integraciones | API autenticada, claves por usuario, CLI y contrato OpenAPI |

## Desplegar la demo

El `Dockerfile` arranca la demo aislada, sin credenciales externas. Configura un único servicio con una réplica y un dominio HTTPS. No necesita Postgres. Sin volumen, el estado vive en almacenamiento temporal; con `ANAQUEL_DEMO_DATA_DIR` en un volumen privado, sobrevive a despliegues. Los espacios no se comparten entre réplicas.

En Railway, guarda estos ajustes directamente en el servicio: Dockerfile detectado en `Dockerfile`, comando `/app/bin/demo-entrypoint bundle exec ruby bin/demo.rb`, healthcheck `/health` con 120 segundos de espera, una réplica y reinicio `ON_FAILURE` con tres reintentos. Deja vacío el campo Railway Config File. No se utiliza el formato obsoleto `railway.json`.

```sh
docker build -t anaquel .
docker run --rm -p 9292:8080 anaquel
```

Para acceso local a ese contenedor usa <http://localhost:9292>. El servidor exige HTTPS para sesiones servidas desde dominios públicos.

| Variable | Valor predeterminado |
| --- | --- |
| `PORT` | `9292` local; `8080` en Docker |
| `BIND` | `127.0.0.1` local; `0.0.0.0` en Docker |
| `ANAQUEL_DEMO_MAX_SESSIONS` | `30` visitantes simultáneos |
| `ANAQUEL_DEMO_TTL` | `86400` segundos de inactividad |
| `ANAQUEL_DEMO_DATA_DIR` | Opcional: directorio privado en un volumen persistente |

## Instalación propia

La aplicación normal se inicia con `bundle exec ruby app.rb`. Usa una base PostgreSQL dedicada mediante `DATABASE_URL`, define `BIND` y `PORT`, y configura `ANAQUEL_ACTORES` como un objeto JSON de resúmenes SHA-256 de claves aleatorias. Cada entrada contiene `operator`, `role` y `location`; los roles son `gerencia`, `caja`, `almacen`, `contabilidad` y `compras_agente`. Guarda las claves originales fuera del repositorio y distribúyelas solo al personal correspondiente.

La aplicación crea su esquema al arrancar. La demo utiliza una entrada independiente y nunca adopta `DATABASE_URL`, credenciales fiscales ni archivos de una instalación existente. El modo normal no carga los adaptadores de simulación.

Las escrituras de la API requieren `Idempotency-Key`. Consulta `/guia-de-agentes` y, con autenticación, `/api/v1/openapi.json`. La CLI está en `bin/anaquel`.

## Verificación

```sh
bundle exec ruby test/demo.rb
bundle exec ruby test/sesiones_web.rb
bundle exec ruby test/commitments.rb
bundle exec ruby test/ventas_comparativo.rb
bundle exec ruby test/conteo_fisico.rb
bundle exec ruby test/precio_abierto.rb
```

`test/demo_browser.rb` prueba navegación y diseño móvil contra una demo ya iniciada. Configura `CHROMIUM_BINARY` con un ejecutable `chrome-headless-shell` y `ANAQUEL_DEMO_URL` con la URL local. Los ensayos que requieren Postgres, un navegador o un PAC se ejecutan explícitamente y no forman parte de esa lista.

## Licencia

Código disponible bajo la **Anaquel Source-Available No-Resale License 1.0**. Permite uso personal y comercial interno, estudio, modificación y distribución gratuita; prohíbe vender copias del software o versiones derivadas. No es una licencia open source según la definición de OSI. Consulta [LICENSE](LICENSE) para conocer los términos completos.

Las fuentes incluidas conservan sus licencias originales en `web/fonts`. Las dependencias tienen sus propias licencias.
