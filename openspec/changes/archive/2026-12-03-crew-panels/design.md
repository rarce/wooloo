# Crew en los paneles de Wooloo

Propuesta para la app macOS · Modo de uso: operar un Space mientras se trabaja en la terminal. Los rótulos propuestos están en inglés, como la interfaz actual.

## Qué cambia para quien trabaja en un Space

Desde **AGENTS → Crew**, la persona podrá preparar el equipo, reconocer sus roles y abrir una terminal existente. Con la terminal enfocada, bastará mirar **CREW STATUS** a la derecha para saber qué trabajo declara cada rol y si el coordinador necesita una decisión. El editor y el tablero completo seguirán disponibles desde el menú del Space.

## Revisión del flujo actual

| Momento | Observación | Decisión |
|---|---|---|
| Descubrir Crew | El recorrido documentado comienza con clic secundario en el nombre del Space en la barra inferior. Es fácil conocer la lista de agentes y desconocer Crew. | Añadir el selector visible en AGENTS y conservar las entradas contextuales dirigidas al Space pulsado. |
| Configurar roles | La hoja de 700 × 480 pt ya ofrece lista, instrucciones y checkout. El lápiz en la lista representa al escritor, pero también puede leerse como «editar». | Mantener lista y detalle. Identificar al rol escritor con el texto “Board writer” y ofrecer “Make board writer” para transferir la responsabilidad a otro rol. |
| Pasar de editar a arrancar | La barra inferior cambia al guardar. El plan aparece bajo las instrucciones del rol seleccionado, aunque sus efectos abarcan todo el equipo. | Reservar el pie para confirmar la operación actual. Presentar el plan como una etapa del equipo con su propio foco. |
| Seguir el trabajo | El board reúne tareas, decisiones, historial y terminales en una hoja. Consultar una tarea interrumpe la interacción con la terminal. | Extraer una lectura breve al inspector y mantener el detalle completo en Crew Board. |

Evidencia: [guía de uso](../../../../docs/crew.md), [captura de roles](../../../../docs/images/crew/crew-roles.png), [editor actual](../../../../wooloo/CrewSpaceView.swift) y [board actual](../../../../wooloo/CrewBoardView.swift). La captura ilustra la composición; el código vigente también incluye “Crew Skill…”.

## Una ventana, dos preguntas

Ejemplo con el Space «API» seleccionado y datos ilustrativos. Cada columna conserva el fondo, separadores, tipografía y escala del panel existente.

~~~text
Izquierda                      Centro                 Derecha
SPACES                                                EXPLORER
  API                          Terminal del revisor     Files  Changes  …
                                                        ▸ Sources
AGENTS                                                ─────────────────────────
  Agents  [Crew]                                      ▾ CREW STATUS
  API                              $ …                  1 urgent decision
  lead        Board writer                              lead · Reviewing
  reviewer                                              Check migration plan
  Manage Crew…                                          reviewer · Working
  Preview startup…                                      Review schema changes
                                                        Open board…
                                                      ─────────────────────────
                                                      ▸ GITHUB
~~~

### Izquierda · composición y acceso

El selector segmentado aparece debajo de AGENTS. **Agents** es la selección inicial. Conserva las filas, selección de terminal, menú Herdr View, seguimiento y filtro de Space existentes. Estos controles viven dentro de Agents. Volver desde Crew recupera filtros y posición. El tab elegido pertenece a la ventana. Cambiar de Space actualiza el contenido de Crew aunque Agents estuviera mostrando agentes de todos los Spaces.

**Crew** muestra el nombre del Space y los roles en orden de manifiesto. Sin manifiesto, una frase explica “Create a crew to define roles for this project” y **Set up crew…** abre la hoja con el preset editable. **Create Crew** es la confirmación que escribe el manifiesto. Después de crear, el foco vuelve al primer rol si se cierra la hoja. En un crew existente, **Manage Crew…** abre el editor y **Preview startup…** abre el plan. Para una coincidencia de terminal verificada, la fila ofrece **Open terminal**; con varias instancias presenta un selector por dirección. Sin coincidencia, la fila sigue permitiendo inspeccionar el rol. Mostrar el diagnóstico si Core no puede confirmar las instancias.

### Hoja · configurar, revisar y ejecutar

1. **Set up crew / Manage crew.** Encabezado con Space y raíz copiable. Roles a la izquierda; nombre, proveedor, checkout, instrucciones y escritor a la derecha. El preset puede revisarse antes de escribir. Añadir un rol enfoca su nombre. Los controles de orden y eliminación tienen nombres accesibles. Identificar el campo inválido y conservar el borrador. Mantener la protección al cerrar o recargar con cambios.
2. **Save changes / Create crew.** Indicar la raíz principal compartida también al entrar desde un worktree. Un conflicto de revisión conserva las ediciones para comparación y ofrece recargar con confirmación. Eliminar una definición explica el efecto en la sesión existente y respeta las restricciones del auxiliar. “Crew Skill…” mantiene la revisión del diff y la instalación explícita.
3. **Preview startup.** Mostrar qué hará el auxiliar por rol, los pasos de worktree y las advertencias. El plan usa la configuración guardada. Para cambios pendientes, ofrecer guardar y volver a calcular. **Start or recover** exige un plan vigente del mismo contexto. Un cambio externo o de contexto invalida la confirmación.
4. **Startup result.** Enumerar las instancias recuperadas o creadas con acceso a su terminal. Ante éxito parcial, conservar los resultados disponibles, explicar el fallo y ofrecer recalcular antes de reintentar. Devolver el foco a la terminal elegida o al control que abrió la hoja.

### Derecha · trabajo declarado

Insertar un disclosure **CREW STATUS** entre Explorer y GitHub, tanto con GitHub abierto como plegado. Para un crew con board válido, abrirlo inicialmente. Sin manifiesto, dejarlo plegado; al expandir ofrece “Set up crew…” mediante el mismo flujo. Recordar el plegado manual por ventana y Space. Al plegar, queda el encabezado y se devuelve altura al explorador.

Ordenar el resumen por decisiones urgentes del propietario y luego por el orden de sesiones del board. Cada fila contiene rol, estado declarado y tarea actual (`now`); hasta tres filas y “Open board…” para ver todas, próximos pasos, notas, actividad y decisiones por prioridad. La cifra de urgencias cuenta entradas de `owner.urgent`. El texto íntegro de una decisión está disponible en el board. La hora de actualización del escritor aparece en el detalle; la hora local de última lectura válida acompaña cualquier dato retenido por error. La actividad de la terminal se muestra en Crew a la izquierda. El inspector nunca deduce progreso, totales de tareas ni porcentajes a partir de sesiones.

En una ventana baja, conservar las cabeceras accesibles y reducir primero el cuerpo de Crew a una fila y acceso al board. Respetar los mínimos actuales de Explorer y GitHub donde quepan. Si no caben, usar resumen plegable y scroll accesible antes de recortar controles. En ancho reducido, partir la tarea en dos líneas, truncar el centro de rutas y dejar el texto completo accesible en el detalle. Usar los valores de tipografía y colores del tema de Wooloo, incluidos claro y oscuro. Estado con texto, foco nativo, flechas en el selector, Espacio para desplegar y etiquetas VoiceOver que agrupen rol, estado y tarea. Una actualización del board conserva foco y posición.

## Contrato de estados

| Situación | Respuesta visible |
|---|---|
| Sin selección, raíz inaccesible, desconexión, SSH o backend TUI | Crew explica el requisito que falta; ofrecer seleccionar un Space con checkout Git y Core local cuando corresponda. Crew Status queda plegado con la misma explicación al abrirlo. |
| Carga o cambio de Space | Limpiar datos del contexto anterior, anunciar carga breve y descartar respuestas tardías. |
| Manifiesto existente de solo lectura | Mostrar roles y razón de capacidad; ofrecer inspección. Un manifiesto inválido presenta diagnóstico, ruta y relectura. |
| Manifiesto válido, board ausente | “Waiting for the crew board”; acceso al plan y al rol escritor. Un board válido sin sesiones muestra “No tasks reported”. |
| Board wiki | Explicar el modo wiki y mostrar la ruta si se conoce. Evitar sugerir cifras. |
| JSON inválido o lectura fallida | Conservar solo la última lectura válida del mismo tablero, rotulada con hora y error. Sin lectura previa, mostrar diagnóstico y “Retry”. Si falla la observación automática, habilitar refresco manual. |

## Integración y verificación

Resolver Crew desde el Space seleccionado y la conexión, con raíz canónica y sesión Core. El directorio que se explora en Files o un cambio de pestaña de la terminal puede diferir del proyecto del crew. Compartir un lector de board entre resumen y hoja, aprovechando el observador y la generación de CrewBoardModel; liberar la observación al cambiar de contexto o cerrar la ventana. Mantener operaciones de disco, auxiliar y listado de terminales fuera del hilo principal. Los resultados tardíos tampoco deben mover el foco. [Panel izquierdo y selección](../../../../wooloo/ContentView.swift) · [Disposición del inspector](../../../../wooloo/WorkspaceBrowserView.swift)

Validar en un checkout temporal con Core local aislado:

- Partir sin manifiesto, abrir y cancelar la configuración, comprobar que no se escribió ningún archivo. Crear dos roles, asignar escritor, guardar, previsualizar y arrancar. Repetir la recuperación y comprobar las direcciones.
- Volver a Agents y verificar filtros, navegación y foco. Cambiar entre dos Spaces con roles homónimos mientras hay una lectura pendiente; cada panel debe identificar el proyecto correcto.
- Con la terminal enfocada, cambiar una tarea y añadir una decisión urgente por reemplazo atómico. Ver el mismo resultado en resumen y board sin perder el cursor. Corromper y restaurar el JSON; verificar el aviso, su hora y su desaparición.
- Recorrer con teclado y VoiceOver los dos tabs, el editor y los disclosures, con GitHub abierto y cerrado, en ventana mínima y con tipografía ampliada. Verificar que una actualización no roba el foco y que GitHub y Explorer siguen siendo alcanzables.

Al entrar en Crew Status se libera el foco del árbol (`treeFocused`); Suprimir y los atajos de Files solo actúan cuando el árbol recupera el foco. Probar los paneles a 160 y 200 pt y el preset inicial de un único rol `lead` como escritor.

## Resultado de la revisión adversarial

El revisor contrastó la propuesta con el código y volvió a leer el documento tras incorporar sus objeciones. El consenso exige preservar el alcance de Agents, confirmar por separado creación y arranque, aislar los datos por contexto, distinguir tareas de terminales, mantener accesibles los tres encabezados y limitar los atajos del árbol a su foco. La prueba en una ventana real queda como criterio de aceptación de la implementación.
