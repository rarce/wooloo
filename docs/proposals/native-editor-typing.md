# Escritura nativa en Wooloo

## Decisión propuesta

Evolucionar CodeEditSourceEditor y CodeEditTextView en la pestaña de código de Wooloo. Usar Zed para contrastar tres aspectos que se sienten al escribir: cuánto tarda en aparecer una tecla, dónde queda el cursor y cuántas correcciones manuales exige terminar una frase o un bloque. El alcance comprende entrada de texto, selección, borrado, sangría, deshacer y desplazamiento causado por la escritura. El proyecto conserva AppKit y los servicios actuales del ADE.

La primera entrega propuesta es reproducir una fricción cotidiana y corregirla de extremo a extremo. El orden de los candidatos depende de lo observado. Una tarea de dos minutos sirve de referencia: escribir una instrucción con acentos en Markdown, editar un bloque Swift con llaves, corregir una palabra cerca del borde de la ventana y deshacer una edición en tres cursores. Anotar en qué tecla hubo una pausa, un salto o una corrección inesperada.

## Prioridad según el uso real

Los tres gestos reportados son doble clic, selección con ⌘⇧ y flechas, y movimiento sostenido por el documento. Tienen prioridad sobre sangría y pares. Usar el mapa macOS predeterminado de Zed como referencia. Con ⌘⇧← y ⌘⇧→ se extiende hasta el límite de la fila visual, con parada en la sangría al ir hacia la izquierda. Con ⌘⇧↑ y ⌘⇧↓ se extiende hasta el extremo del documento. En una línea larga con ajuste de ancho, ⇧↓ debe avanzar una fila visual. [Mapa de Zed](https://github.com/zed-industries/zed/blob/main/assets/keymaps/default-macos.json)

Ejercitar el doble clic en ambas mitades de la última letra de `café_name.next`, luego sobre el punto y dentro del segundo identificador. Comparar el texto seleccionado y su ancla al extenderlo con el teclado. En las flechas, comparar el recorrido dentro de la pantalla con el que cruza el margen. Registrar por separado retardo inicial de repetición de macOS y tiempo de respuesta por evento.

Un colaborador relató lentitud y parpadeo en su experiencia con CodeEdit. El proyecto publicó por separado una corrección de retraso del cursor vinculada al layout. Son pistas para comprobar dibujo y movimiento bajo repetición; ninguna identifica la causa del síntoma en Wooloo. [Experiencia publicada](https://www.reddit.com/r/SwiftUI/comments/1qwe9uv/neon_vision_editor_a_lightweight_and_modern_text/) · [Corrección upstream](https://github.com/CodeEditApp/CodeEditTextView/pull/109)

La integración SwiftUI también podía devolver al controlador exactamente los rangos que este acababa de publicar. Recrearlos perdía el extremo activo, la afinidad de fila y la columna preferida, incluso cuando el rango visible parecía idéntico. El controlador conserva esos datos cuando recibe las mismas selecciones; un rango distinto sigue moviendo el cursor. [Integración del cursor](../../Vendor/CodeEditSourceEditor/Sources/CodeEditSourceEditor/Controller/TextViewController+Cursor.swift)

### Medición del movimiento horizontal

Comparación local del componente de `f028aaa` con el parche, ambos compilados con Swift sin optimización y con la misma instrumentación de perfiles. En una ventana AppKit de 700 × 440, un único cursor parte del offset 10 en 10.000 líneas idénticas de texto Unicode. Se alternan `moveRight` y `moveLeft`, se descartan 20 movimientos de calentamiento y se cronometran 400 llamadas. Se alternó el orden de las versiones en cinco pares de ejecuciones.

| Ajuste de línea | p50 anterior (ms) | p50 nuevo (ms) | p95 anterior (ms) | p95 nuevo (ms) |
|---|---:|---:|---:|---:|
| Desactivado | 0,162 | 0,013 | 0,240 | 0,014 |
| Activado, línea que cabe en una fila | 0,414 | 0,040 | 11,236 | 0,147 |

Cada celda muestra la mediana de las cinco corridas. El Mac tenía otros procesos activos. El ejercicio mide el trabajo síncrono del componente al mover el cursor ya visible. Al salir de la pantalla, o cuando una línea realmente ocupa varias filas o su geometría sigue pendiente, el editor conserva el recorrido que actualiza el layout. La latencia de presentación en pantalla y la comparación perceptual con Zed siguen sin medirse.

## Punto de partida

La pestaña conecta el texto y las selecciones con SwiftUI. Al cambiar el texto de un archivo, el modelo incrementa su revisión y recorre los caracteres UTF-16 para reconstruir los comienzos de línea. La vista también escucha cambios para actualizar estructura y búsqueda. Son sitios concretos donde perfilar. Los observadores, por sí solos, no indican cuánto trabajo se ejecuta con los paneles cerrados. [Integración del editor](../../wooloo/WorkspaceDocumentView.swift) · [Índice de líneas](../../wooloo/EditorDocumentMetadata.swift)

El controlador ya instala filtros de apertura y borrado de pares, salto de línea, tabulación y espacios. El inventario local también recoge correcciones de anclaje, ajuste de línea, geometría bidireccional y agrupación de ediciones. Las primeras pruebas deben pasar por los comandos y filtros reales para saber qué casos cubren en conjunto. [Formación de texto](../../Vendor/CodeEditSourceEditor/Sources/CodeEditSourceEditor/Controller/TextViewController+TextFormation.swift) · [Parches existentes](../../Vendor/PATCHES.md)

## Comparación reproducible

Registrar versión de Zed, revisión de Wooloo, teclado, macOS, pantalla y frecuencia, tamaño de ventana, fuente, sintaxis, sangría y ajuste de línea. Usar archivos desechables idénticos, desactivar predicciones y formateo en Zed y alternar el orden de las aplicaciones. Registrar por gesto el texto inicial y final, los rangos seleccionados, la fila visible del cursor y el efecto de deshacer. La documentación de Zed permite fijar el comportamiento de referencia para pares y selecciones. Para los demás gestos, recoger el resultado en la versión probada. [Ajustes de escritura de Zed](https://zed.dev/docs/reference/all-settings)

| Gesto | Qué observar y cuándo intervenir |
|---|---|
| Escribir una frase y mantener una tecla pulsada | Buscar pausas aisladas, ráfagas de caracteres y desajustes entre glifo y cursor. Repetir arriba, en mitad del archivo y al final de una fila envuelta. |
| Escribir un par y teclear el cierre | En Zed con ajustes predeterminados, el cierre generado se puede atravesar. Ante un cierre preexistente, el mismo gesto puede insertar otro. Probar ambos, seleccionar una palabra y escribir un paréntesis para envolverla, y probar un apóstrofo dentro de una palabra Markdown. |
| Pulsar Enter, Tab y retroceso dentro de un bloque | Registrar texto y columna tras cada tecla entre llaves, en una línea con sangría y en prosa. Repetir con tabuladores, espacios y CRLF. Corregir únicamente divergencias que obliguen a reajustar texto o cursor en el flujo elegido. |
| Seleccionar tres ocurrencias, reemplazar y deshacer | Una edición simultánea debe poder revertirse como unidad. Probar selecciones de distinta longitud y estados diferentes por cursor, incluido un cierre generado junto a otro literal. |
| Componer una vocal, confirmar texto IME y pegar varias líneas | Comprobar composición, cancelación, reemplazo y portapapeles. La inserción de un bloque debe conservar su contenido según la acción de pegado. Detectar cualquier filtro que interprete el bloque como una sucesión de pulsaciones. |

## Entregas y criterio de decisión

1. **Línea base en la app.** En Release, medir una pestaña de Wooloo con documento corto y otra con un archivo de trabajo próximo al límite normal de apertura. Incluir texto plano y código resaltado, primero con búsqueda cerrada y después con coincidencias visibles. Registrar por separado recepción del evento, edición, actualización del documento y primer dibujo que contiene el cambio. Usar trazas sin contenido del documento. El benchmark existente aísla el componente y permite contrastar el coste del motor con el de la pestaña completa. [Benchmark](../../scripts/editor-bench.sh) · [Alcance de las mediciones](../perf/README.md)
2. **Una corrección demostrable.** Si aparece un fallo funcional, escribir el caso fallido en el editor alojado y modificar el filtro, la selección o el desplazamiento responsable. Si domina un coste por tecla, perfilar primero el escenario lento. Por ejemplo, si domina reconstruir metadatos, ensayar la actualización del índice a partir del rango editado y contrastar su resultado con una reconstrucción completa después de cada operación. Conservar la reconstrucción para carga, restauración y reemplazos completos. Situar el cambio en Wooloo si el coste está en la integración, o documentar el parche vendorizado si pertenece al motor.
3. **Aceptación.** Para comportamiento, exigir que la secuencia reproducida termine con texto, selección, historial y viewport esperados. Para latencia, comparar cinco corridas alternadas por versión de al menos 200 eventos por escenario; publicar p50, p95 y los eventos más lentos por corrida. Aceptar la mejora si reduce el p95 más que la variación entre corridas base en al menos cuatro de cinco comparaciones y el documento corto conserva su fluidez. Conservar también una comparación manual del gesto original: si sigue siendo incómodo, reabrir el diagnóstico. Construir la app firmada, ejecutar la suite macOS y el benchmark existente, y repetir el recorrido en una sesión Herdr aislada antes de integrar.

## Revisión adversarial

| Objeción | Revisión incorporada y condición de rechazo |
|---|---|
| Un benchmark más rápido podría ocultar que el cursor salta tras cada tecla. | Medir en la pestaña completa y verificar la posición visible después de dibujar. Un salto reproducible en la secuencia objetivo impide aceptar el cambio aunque mejore el tiempo medio. |
| El final del manejador o del dibujo podría confundirse con el instante en que se ve el carácter. | Etiquetar los intervalos según sus extremos. Para comparar latencia visible con Zed, usar la misma captura externa de alta velocidad en ambas apps o limitar la comparación a comportamiento. Un intervalo interno de Wooloo no admite una comparación numérica con una grabación de Zed. |
| Un índice incremental puede parecer correcto hasta unir CR y LF, borrar medio rango multibyte o deshacer varias selecciones. | Comparar longitudes UTF-16, comienzos de línea y tipo de EOL contra el índice completo después de ediciones válidas cerca de CRLF, emoji y separadores Unicode, incluyendo undo/redo. Rechazar el cambio ante cualquier diferencia. |
| Agrupar o retrasar actualizaciones podría perder la última pulsación al cambiar de Space o cerrar una pestaña SSH. | Mantener inmediato el texto autoritativo. Si la solución difiere trabajo derivado, asociarlo al documento y su revisión, descartar resultados obsoletos y probar escribir seguido de guardar, cerrar o restaurar sin pausa. |
| Un filtro que se salta cualquier cierre coincidente puede comerse un carácter literal o romper la composición. | Distinguir cierre generado y literal por cursor; probar movimiento, edición posterior, pegado y texto marcado antes de activar el cambio. Si el caso ya funciona, conservar el filtro existente. |
| La referencia podría premiar una convención de Zed que estorba al redactar instrucciones en un ADE. | Evaluar código y prosa por separado. Priorizar el fallo que interrumpe el trabajo cotidiano. Si ambas apps pasan los gestos propuestos, registrar una sesión representativa y localizar la fricción antes de añadir opciones. |

**Dictamen actualizado.** Los casos reproducidos justifican corregir el doble clic junto a puntuación, conservar el ancla de selección y evitar otra pasada de layout al mover un cursor visible. Las mediciones de flechas y los eventos AppKit prueban esos recorridos. La comparación perceptual con Zed sigue pendiente. Volver sobre metadatos o pares cuando una tarea de escritura señale alguno de esos caminos.
