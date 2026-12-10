# Memoria del cliente RPC durante sesiones largas

Propuesta para Wooloo sobre Herdr Core · 10 de diciembre de 2026

## Decisión propuesta

Acotar la vida de los objetos temporales de Foundation en el lector RPC y en los dos hilos persistentes que solicitan el estado de la sesión. El lector de la conexión liberará los temporales al procesar los datos recibidos. El observador de la sesión hará lo mismo al construir y entregar cada snapshot. El hilo de presentación drenará los temporales de cada vuelta activa que consulta o modifica el árbol de terminales. El criterio de éxito es que una sesión de tamaño constante pueda seguir procesando actualizaciones sin que los objetos de respuestas anteriores sigan acumulándose.

## Evidencia y límites

En Wooloo 0.3.32 instalado en macOS 26.6.2, tras 94 minutos, vmmap midió 31,0 GB de huella física, 30,4 GB asignados en la zona principal y unos 203 millones de asignaciones activas. La fragmentación era del 1 %. Los 30,1 GB de MALLOC_SMALL intercambiados explican por qué medir solo el RSS oculta casi todo el crecimiento. El observador estaba construyendo snapshots en 21 de 52 muestras de pila. Se desconoce si este PID era la instancia que el usuario identificó como wooloo-dev.

En un ejecutable optimizado se usaron CoreConnection y CoreProtocol de v0.3.32, el transporte real por tuberías y un servidor sintético. El cliente hizo peticiones secuenciales de terminal.list con 40 terminales fijas. Se midió el aumento de bytes vivos con malloc_zone_statistics entre la primera respuesta y 300 respuestas adicionales.

| Pool del lector | Pool del solicitante | Aumento |
|---|---|---:|
| Ausente | Ausente | 18,5 MiB |
| Ausente | Presente | 13,1 MiB |
| Presente | Ausente | 5,5 MiB |
| Presente | Presente | 0,16 MiB |

En un ensayo extendido con ambos pools, las muestras cada 100 respuestas entre las iteraciones 600 y 2.000 registraron 490.032 bytes y 8.120 asignaciones vivas. En el control sin pools, heap encontró diccionarios, cadenas, arrays y almacenamiento de NSData entre los tipos principales. El ensayo ejercitó la llamada usada por el observador. Falta comprobar la ruta completa de doc.get, terminal.list, conciliación, entrega a la interfaz y presentación concurrente. Estos datos demuestran un mecanismo reproducible. La fracción de los 31 GB atribuible a este mecanismo sigue abierta.

## Diseño e invariantes

1. En CoreConnection.readFrames, conservar el decodificador fuera del pool. Procesar primero los bytes sobrantes del saludo. Liberar los temporales de decodificación y de los callbacks al terminar el lote disponible, antes de la próxima lectura bloqueante. Acotar también los temporales de availableData y conservar en el decodificador los bytes incompletos entre lecturas. Un pool alrededor de toda la vida del hilo pospondría su vaciado hasta la desconexión. La variante exacta de producción se medirá de nuevo porque el prototipo agrupaba la lectura siguiente dentro del mismo pool.
2. En CoreSessionWatcher.run, incluir la construcción del arreglo y la entrega síncrona a onChange en el pool, tanto en el snapshot inicial como en cada actualización. Mantener la espera de eventos fuera del pool. Preservar el orden de asignación de secuencia, el registro de la conexión observada y la entrega inicial. Los valores publicados que use otro hilo deben conservar toda su información tras el vaciado.
3. En CoreTerminalPresentation.run, el hilo de presentación también llama a backend.arrangement al actualizar el árbol. Acotar el trabajo de cada vuelta después de la espera de wake, incluidas las ramas de árbol estable y de árbol modificado. Conservar la semántica de continue, salida por cancelación, entrega de superficies y limpieza al desconectar. La necesidad de cubrir este tercer hilo surge de la ruta compartida en el código. Su contribución al pico sigue sin cuantificar.
4. Mantener el mismo orden de frames, créditos y callbacks. Comprobar que EOF, cancelación, errores de decodificación y cierre despiertan a quienes esperan, y que finish sigue ejecutándose una sola vez. Vaciar cada pool con los locks de la conexión liberados.

## Validación para aceptar el parche

- **Prueba controlada de asignaciones.** Conservar el ensayo reproducible en el repositorio al implementar. Ejecutar tres pares control/parche en procesos nuevos, con la misma carga y configuración. Registrar bytes y bloques vivos cada 100 respuestas. Para esta carga se propone aceptar un crecimiento máximo de 1 MiB entre las muestras 600 y 2.000 en cada ejecución corregida, incluida cualquier muestra intermedia respecto de la 600. Exigir que el control reproduzca crecimiento sostenido y que se reciban las mismas respuestas. El umbral corresponde a este ensayo.
- **Pruebas de corrección.** Ejecutar la suite macOS y revisar los casos de frames parciales y agrupados, datos iniciales tras el saludo, crédito, errores RPC y cierres. Ejercitar el observador real con eventos espaciados por confirmación de entrega y contar snapshots completados, dado que puede agrupar señales. Cubrir también el uso diferido de un snapshot después del vaciado, la cancelación del observador y la reconexión. Reutilizar los casos existentes en woolooTests/CoreConnectionTests.swift.
- **Aplicación real.** Comparar dos builds Release con la misma base y configuración en una sesión Core local desechable y distinta de la principal. Usar terminales y documentos de tamaño constante, con reposo inicial, cambios repetidos de estado, alternancia entre dos pestañas y dos disposiciones de paneles, y reposo final. Repetir la misma secuencia completa al menos tres veces por build después del calentamiento. Registrar por separado una fase de salida PTY continua. Mantener las métricas de dibujo desactivadas durante la medición de memoria. Muestrear huella física del PID de la app, bytes y bloques vivos, tiempo y actualizaciones completadas al inicio y en intervalos iguales. Anotar PID, build, carga y duración. Comparar por ciclo y por actualización. Usar las variaciones de las muestras en reposo como referencia de ruido. Para dar por validada la mejora en la app, el control debe reproducir el crecimiento y el candidato debe volver a una banda estable al terminar ciclos equivalentes. Si las curvas son ambiguas, extender la corrida y mantener abierta la verificación. Un resultado sintético favorable por sí solo no permite cerrar el incidente.
- **Rendimiento y diagnóstico residual.** Comparar la latencia p95 del RPC y de la entrada del terminal en corridas separadas con instrumentación idéntica. Si aparece crecimiento residual, perfilar asignaciones en la app de prueba y distinguir el hilo de presentación, los snapshots pendientes y la diferencia entre bytes PTY recibidos y consumidos. Si hay una regresión repetible de latencia o corrección, revisar la granularidad del pool antes de integrar.

## Alternativas consideradas

Reducir el número de parseos JSON puede bajar el coste por respuesta, pero los temporales restantes siguen necesitando una vida acotada. Agrupar snapshots o demorar créditos cambia la entrega de estados y el comportamiento bajo carga. El ensayo reprodujo el problema con una petición en curso y sin interfaz o PTY. Esos cambios requieren evidencia específica. El límite de stderr en WorkspaceFiles es una mejora independiente. Las métricas de dibujo eran opcionales y estaban desactivadas en el proceso medido.

## Resultado de la revisión adversarial

El autor y el revisor independiente acordaron este diseño el 10 de diciembre de 2026 tras dos rondas. La revisión inicial objetó que el hilo de presentación recorre la misma ruta RPC que el observador, que el prototipo podía retener el último lote durante una lectura bloqueante y que un solicitante sintético omite la agrupación real de eventos. La versión acordada incorpora el tercer hilo, separa la liberación de la próxima espera y exige contar snapshots entregados por el observador real. También separa la corrida de memoria sin métricas de la corrida de latencia instrumentada. Tras releer la propuesta, el revisor confirmó que esas objeciones estaban resueltas. La aceptación del parche depende de los resultados de las pruebas anteriores.

## Ensayo reproducible

En macOS, ejecutar `scripts/core-rpc-memory.sh` desde el checkout. Acepta como argumento opcional la revisión de control y utiliza v0.3.32 por defecto. Compila el lector y el protocolo en Release, inicia un servidor por tubería para cada proceso y comprueba tres pares control/candidato. Cada muestra indica iteración, bloques vivos y bytes vivos. El cliente de prueba reproduce el alcance del pool del solicitante alrededor de terminal.list. La prueba del observador real se encuentra en woolooTests/CoreConnectionTests.swift.

En las tres comparaciones del 10 de diciembre el control creció entre 90.056.032 y 90.078.832 bytes entre las iteraciones 600 y 2.000. Los máximos sobre la muestra 600 con el parche fueron 16.384, 16.384 y 27.456 bytes respectivamente.

## Validación en la aplicación

Se compararon dos apps macOS arm64 firmadas ad hoc, construidas desde el mismo árbol de trabajo. La única diferencia en las fuentes de la app fueron los pools del lector, observador y presentación. Ambas usaron Release con optimización por archivo. La optimización de módulo completo de Swift 6.4.2 produjo una aserción interna en AllocBoxToStack al compilar subscribe(on:), reproducida también con las fuentes de control. El ajuste de compilación se limitó a los proyectos temporales de medición.

Cada proceso se conectó a un Herdr Core 0.1.23 local con socket privado y 20 terminales. En cada ciclo se alternaron pestañas y disposiciones de paneles y se cambiaron etiquetas 64 veces. Antes del siguiente cambio se comprobó que el cliente hubiera recibido una respuesta terminal.list con la etiqueta esperada. Una fase separada generó salida PTY. Se midió el PID de la app con vmmap, con las métricas de dibujo desactivadas.

| Medición de la app | Control | Con los pools |
|---|---:|---:|
| Bytes asignados tras el calentamiento, zona principal de malloc | 44,2 MiB | 24,0 MiB |
| Bytes asignados tras tres ciclos adicionales | 103,8 MiB | 24,5 MiB |
| Bloques vivos tras esos tres ciclos | 466.931 | 148.755 |
| Huella física tras la fase PTY y el reposo final | 153,7 MiB | 80,6 MiB |
| Huella física máxima registrada durante la corrida | 383,8 MiB | 308,1 MiB |

El control repitió un aumento de unos 20 MiB por ciclo. El incremento entre los mismos puntos bajó a 0,5 MiB con el parche. En una corrida adicional del candidato con ocho ciclos, la huella al finalizar cada ciclo estuvo entre 65,2 y 81,1 MiB y terminó en 71,6 MiB tras el reposo. El muestreo del heap mostró crecimiento residual en bloques Objective-C, dependencias de observación y controles de AppKit. Atribuir esas asignaciones a un propietario requiere pilas de asignación o referencias de retención. El pico transitorio y la atribución exacta de los 31 GB del incidente original siguen siendo mediciones distintas.

Con ambas apps ya compiladas se alternaron cuatro corridas de 100 pulsaciones. La sonda identificó las 100 en pantalla en cada corrida. El p95 estimado hasta pantalla fue de 27,0 y 22,8 ms en el control, y de 25,8 y 27,1 ms en el candidato. Una corrida inicial del candidato mientras se compilaba el control había dado 1.766 ms. La carga del equipo afectó a los tiempos. En el ensayo RPC aislado se midió cada llamada completa tras el calentamiento, alternando el orden de cuatro pares de procesos. Los p95 del candidato fueron de 0,333 a 0,340 ms. Tres controles dieron de 0,331 a 0,343 ms y el cuarto dio 1,394 ms.

La suite Debug ejecutó 1.760 pruebas, con 19 omitidas y un fallo en la imagen de referencia unicode-scroll. Esa prueba dibuja una superficie fija con TerminalRenderHarness y encontró 5.480 píxeles diferentes. La suite CoreConnectionTests terminó con 59 pruebas, seis omitidas y cero fallos, incluidas las comprobaciones del saludo, entrega diferida de snapshots, cierre y reconexión.

Los benchmarks de terminal finalizaron en Release. El E2E del backend TUI en una sesión aislada cubrió salida ASCII y 100 pulsaciones. Al reproducir la traza, todas las revisiones dibujadas coincidieron con las enviadas por Herdr.
