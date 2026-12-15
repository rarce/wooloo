# Crew nativo para Claude Code

**Estado:** épica #326 (2026-12-14), revisada tras una revisión adversarial. Sustituye el motor herdr-crew empaquetado por una implementación en Swift, solo para Claude Code, sobre herdr-core local.

## Decisiones

- **Solo Claude Code.** Codex, pi y agy quedan fuera. Las opciones de Claude pasan a ser de primera clase.
- **Sin herdr-crew.** Al final de la épica wooloo deja de compilar y empaquetar `herdr-crew` y `herdr-crew-up` (`scripts/build-crew.sh`, `Vendor/herdr-crew`, la fase de Cargo de Xcode, `Contents/Helpers`). Todo lo que hacía el auxiliar se implementa en wooloo. Hasta alcanzar paridad, el auxiliar sigue disponible detrás de un ajuste.
- **`.herdr/crew.toml` compatible.** wooloo lee y escribe la parte Claude del formato de herdr-crew y conserva comentarios, claves y tablas que no entiende. Un crew con roles que no son Claude se muestra en modo lectura con el motivo.
- **Adopción de crews existentes.** wooloo reconoce las terminales y sesiones que arrancó el auxiliar y las reanuda con su propio arranque.
- **Mensajería nativa más CLI de wooloo.** Primero `ListAgents`/`SendMessage` de Claude; como respaldo, un ejecutable Swift de wooloo que entrega por herdr-core.
- **Fuera de alcance:** hosts SSH y el servidor Herdr TUI. Crew sigue exigiendo herdr-core local, como hoy (`WoolooCrew.swift`).

## Contrato v1 con lo que ya está corriendo

Las sesiones que arrancó el auxiliar dependen de detalles que la implementación nativa debe mantener al adoptarlas, para que el `wooloo-peer` antiguo, citado en sus prompts grabados, siga funcionando:

- **Etiquetas de terminal:** `crew.core`, `crew.project`, `crew.tab`, `crew.agent=<rol>`, `crew.kind=claude`, `crew.session=<uuid>`, `herdr.space`, `herdr.tab`, `wooloo.space`.
- **Línea de arranque:** `claude --session-id <uuid>` o `--resume <uuid>`, `-n <nombre>` (ver "Nombres de sesión"), `--append-system-prompt-file .herdr/prompts/<rol>.txt`, opciones del rol, y `start_message` como argumento posicional, no escrito después (así el diálogo de confianza no lo pierde). **Diferencia con el auxiliar:** si algún argumento es de los que aceptan varios valores (`--add-dir`, `--allowed-tools`, `--disallowed-tools`, `--tools`), el mensaje va tras `--`, o Claude lo leería como uno de ellos; el auxiliar lo escribe sin `--` (lo ve ya con el `--add-dir <raíz>` de un rol en worktree).
- **Variables:** `CREW_HC_BIN`, `HC_SESSION`, `WOOLOO_CREW_INSTANCE` (igual a `crew.core`) y `CREW_HOST=herdr-core`, puestas con `env -u HC_SOCKET … $SHELL -l` como programa de la terminal.
- **Orden del arranque:** `hc run` crea la terminal con un `crew.session` provisional; justo antes de escribir la línea de `claude`, el auxiliar etiqueta `crew.agent`, `crew.kind` y el `crew.session` definitivo, que es el `--session-id` de la conversación.
- **Archivos y bloqueos:** `.git/herdr-crew-sessions.json` con su `herdr-crew-sessions.lock`, `<git-common-dir>/herdr-crew.lock` (`flock`, compartido con la CLI de herdr-crew), registro anti-bucle `herdr-crew-send.json`, `.herdr/status.schema.json` idéntico byte a byte al que genera herdr-crew.
- **CLI antigua:** `--root R wooloo-peer ROL` y `--root R wooloo-send ROL TOKEN` con sus respuestas JSON (`ready`, `submitted`, `uncertain`).

Claude graba el prompt de sistema de cada conversación (`--system-prompt-snapshot`, activo por defecto) y lo reutiliza al reanudar hasta que la conversación se compacta. La ruta del auxiliar en `Application Support/wooloo/runtime/crew/<digest>` puede seguir citada aunque su terminal ya no exista: **esas copias no se borran** (4–9 MB cada una). La CLI nueva se instala igual, por digest, y acepta la sintaxis antigua.

## Nombres de sesión

Hoy un crew arrancado desde wooloo deja sesiones con nombres como `fss-documents-lead-44ae890e-e981-4e00-88b9-6cd67acff230`. No es así en herdr-crew, que pasa `-n <rol>` (`herdr-crew/src/herdr.rs:999`): lo añade el parche de wooloo (`wooloo-v1.patch`, `launch_line`), para que `wooloo-peer` distinga en `ListAgents` dos roles con el mismo nombre en cores o proyectos distintos (`wooloo_messaging.rs:106`). Ese nombre aparece en la caja del prompt, en el selector de `/resume`, en el título de la terminal y en `ListAgents`.

Propuesta:

- **Nombre legible:** `-n <rol>` (o `<rol>-N` para instancias extra), como herdr-crew. Los nombres de rol ya llevan el prefijo del proyecto.
- **Identidad aparte del nombre:** `ListAgents` (comprobado el 2026-12-14 con Claude Code 2.1.346) muestra de cada sesión solo su nombre, una referencia corta (`[4fb0ae]`), el tipo (`interactive`, `bg`), el estado y la antigüedad; no muestra directorio ni id de conversación, y dos sesiones pueden llamarse igual (había dos `globex-dev` vivas). Por eso `SendMessage` solo sirve cuando el nombre del par aparece **una sola vez** en `ListAgents`. Si aparece más de una vez, o ninguna, la entrega va por la CLI de wooloo, que dirige el mensaje a la terminal exacta por su dirección en core. La CLI `wooloo-crew peer` devuelve rol, conversación, checkout y terminal para dejar constancia de a quién se escribió.
- **Antes de arrancar**, el plan avisa si otra terminal viva del mismo core ya lleva ese nombre de sesión.
- **Compatibilidad:** las conversaciones adoptadas conservan su nombre `<rol>-<uuid>` al reanudarse, porque su prompt grabado cita el `wooloo-peer` antiguo, que busca ese formato. Las conversaciones nuevas usan el nombre legible y la CLI nueva **solo en un crew sin conversaciones del auxiliar** (ver "Adopción").

## Adopción

El `wooloo-peer` del auxiliar (`wooloo_messaging.rs`, `identify`, en `Vendor/herdr-crew`) no se fía de una terminal salvo que su `claude` lleve **`-n <rol>-<conversación>`** y `--resume|--session-id <conversación>` en el `argv`. Lo exige del remitente y del destinatario. Por eso:

- **Prompt cambiado desde que empezó la conversación.** Claude guarda el prompt con que empezó una conversación y lo reutiliza al reanudarla, así que editar el prompt de un rol en `crew.toml` no cambia una conversación que ya existe. Al arrancar una conversación, wooloo anota en `wooloo-crew-names.json` (`prompts`, bajo el mismo bloqueo que los nombres, las 512 más recientes) un resumen del texto del prompt del rol y del prompt común tal como están en el manifiesto; no el prompt ya renderizado, que depende de dónde esté instalada la CLI y de quién más forma el crew. El plan avisa, en `resume` y en un rol que ya corre, de que la conversación empezó con un prompt anterior y sugiere una conversación nueva; el aviso forma parte del plan y por tanto del token. Una conversación sin resumen anotado (del auxiliar, adoptada o anterior a esta nota) no se compara nunca: nada dice con qué prompt empezó. Si no se puede anotar el resumen, el arranque sigue con un aviso. Una conversación que se arranca de nuevo con su id porque no había nada que reanudar toma el prompt de ese momento.
- **Conversación nueva para un rol.** En el plan, cada rol que reanudaría (`resume`) ofrece «Start a new conversation»; el aviso de prompt cambiado lleva a esa casilla. Marcarla pide el plan otra vez con ese rol en `freshRoles` (solo el motor propio; el del auxiliar no lo conoce y la hoja no la ofrece): el rol pasa a `create` si su pestaña ya no existe, o a `new` si queda su pestaña inactiva, y los demás siguen reanudando. La elección es del plan que se ve: cerrar la hoja o pedir el plan de nuevo la olvida y no se guarda. El arranque recibe el mismo conjunto y recalcula el plan con él, así que su token solo vale si coincide: un arranque con otra elección se rechaza como plan caducado. La conversación nueva se nombra y se anota como cualquier otra nueva (también en un crew mixto, donde toma el nombre del auxiliar) y pasa a ser la registrada del rol; la anterior queda en el almacén de Claude, pero ya no se reanuda desde aquí. Un rol cuyo agente corre no ofrece la casilla: el plan ya dice que hay que guardar su trabajo y cerrar su pestaña.

- **Nombre al reanudar y al crear.** Una conversación se reanuda con `-n <rol>-<uuid>` salvo que wooloo la haya arrancado él (el auxiliar también pasa `-n` al reanudar). Una conversación nueva se llama `<rol>` solo mientras el crew no tenga ninguna conversación del auxiliar, viva (su `argv` lleva `-n <rol>-<uuid>`) o guardada (la etiqueta `crew.session` de una terminal o una sesión registrada que wooloo no arrancó). Con alguna, la nueva se llama `<rol>-<uuid>` y el prompt antiguo de las demás sigue encontrándola. La CLI nueva acepta ambos nombres. Las conversaciones que el plan sustituye (`create`, `new`) no cuentan: sus prompts se van con ellas. Una conversación que wooloo arranca con el nombre del auxiliar en un crew mixto cuenta, a partir de entonces, como del auxiliar: los nombres legibles solo vuelven tras un arranque nuevo de todos los roles (`fresh`). wooloo anota el id de una conversación que va a llamarse `<rol>` (también el provisional de una pestaña nueva, solo si su rol se llamará así) antes de ponerlo en una etiqueta, para que un arranque interrumpido no deje un crew nombrado como el auxiliar para siempre.
- **Qué conversaciones arrancó wooloo.** `<git-common-dir>/wooloo-crew-names.json` (`{"version": 1, "native": [<uuid>…]}`, las 512 últimas), escrito bajo `herdr-crew-sessions.lock` justo antes de teclear la línea de `claude`. El archivo de sesiones del auxiliar no cambia de formato. **Un archivo ilegible o corrupto cuenta como ausente**: todas las conversaciones se nombran como el auxiliar, que nunca rompe un prompt. Si no se puede anotar una, se nombra así y se avisa.
- **Aviso de nombres en uso.** `sessionNameWarnings` solo avisa de los roles cuya conversación se llamará `<rol>` a secas; `<rol>-<uuid>` no lo comparte nadie.
- **Etiquetas antiguas.** Un crew sin `crew.project` se encuentra por `herdr.space` (`hc::crew_of`). **Diferencia con el auxiliar:** una terminal sin `crew.kind` pero con `crew.agent` (se lanzó un agente para un rol de Claude) se trata como Claude y se reanuda; sin `crew.agent` no hubo lanzamiento y se deja como hoy. Una terminal sin `crew.core` no tiene `WOOLOO_CREW_INSTANCE` en su shell: se reanuda, pero ni el auxiliar ni wooloo pueden identificarla como remitente, así que el plan avisa y no cierra ni sustituye la pestaña. Las pestañas nuevas de un crew adoptado van al Space de wooloo (`wooloo.space`) de su terminal más antigua, igual que al Space de Herdr (`herdr.space`).
- **Sesiones registradas.** El auxiliar 0.16.1 no registra sesiones (`herdr-crew-sessions.json` es de 0.17.0). Un arranque nativo registra la conversación de cada rol de Claude en marcha, la haya arrancado quien la haya arrancado, cuando la etiqueta `crew.session` de su terminal es la conversación que su `claude` ejecuta (`--resume|--session-id`); así, cerrar después una pestaña adoptada da `resume` y no `create`. Lo que ya no tiene terminal y nunca se registró no se recupera, igual que con el auxiliar: no se leen terminales terminadas.
- **Pestaña que se creó pero no llegó a lanzar `claude`.** Un arranque cancelado (por ejemplo, durante un `git worktree add` lento) puede dejar la pestaña de un rol como un shell vacío, con `crew.kind` y el `crew.session` provisional con que se creó. Ese id no es una conversación, y no se anota como de las que nombra wooloo: una pestaña de wooloo (`crew.core` y `crew.kind`) sin `crew.agent`, en la que no se lanzó ningún agente, no cuenta como registro. Sin `crew.agent`, el plan reanuda lo registrado para el rol en `herdr-crew-sessions.json` (con `--resume`, en esa misma pestaña, sin sustituir el registro) o, si no hay registro, dice "Starts a new conversation in its idle terminal" y empieza una nueva en la misma pestaña. Al lanzar, el arranque etiqueta `crew.session` con el id que se lanza, y no con el provisional, para que el siguiente plan no lo reanude. Cualquier otra etiqueta `crew.session` (sin `crew.core` o sin `crew.kind`, como la del auxiliar antes de lanzar) se ofrece como antes, con su aviso.
- **`wooloo-send` antiguo en `done`.** `herdr-crew --root R wooloo-send` (la CLI del auxiliar) no entrega a un rol nativo cuyo agente está en `done` (el caso del #354). Se queda así hasta la fase 12 (#339); los prompts que escribe el auxiliar usan `herdr-crew send`, que sí funciona, y `wooloo-crew send` acepta `done`.
- **Copias del auxiliar.** Nada en wooloo borra `Application Support/wooloo/runtime/crew/<digest>` (`CrewRuntime.executable` solo copia; `testTheToolInstallsByDigestBesideTheHelpersCopies` comprueba que una copia nueva deja la anterior).

## Qué hace hoy el auxiliar y hay que portar

| Pieza | Hoy | Tamaño en herdr-crew |
|---|---|---|
| Manifiesto | parseo, validación con línea y columna, raíz desde worktrees, manifiesto nuevo por defecto | `config.rs` 1759 |
| Edición | `toml_edit` de ida y vuelta, revisión esperada, escritura atómica sin seguir symlinks (`openat` + `NOFOLLOW`), `validate_transition` contra terminales vivas, incluidas las de `~/.local/state/herdr-core/*/terminals.json` | `wooloo_edit.rs`, `files.rs` |
| Tablero | generar esquema, sembrar `status.json`, validar con límite de 4 MiB; tablero wiki con frontmatter | `board/*` 1044 + `frontmatter.rs` 722 |
| Plan | crear, reanudar, reparar, en marcha, detenido, omitir; token de vista previa; `validate_instances` | `plan.rs` 2258 |
| Arranque | `git fetch` + `worktree add --detach`, prompts, terminales con etiquetas, espera del primer plano y del estado OSC, registro de sesiones | `hc.rs` 1169, `herdr.rs` 1058, `git.rs` 708 |
| Mensajería y skill | `wooloo-peer`, `wooloo-send`, instalación revisada de la skill | `wooloo_messaging.rs`, `wooloo_skill.rs` |
| Asistente | `herdr-crew-up` en una terminal; escribe `.gitignore` | `init.rs` 2484 |

El editor (`wooloo/CrewManifest*.swift`) no usa tree-sitter: sustituye en el texto original los rangos de bytes que `CrewTOML` conserva de claves, valores y tablas. En cada guardado vuelve a parsear el resultado y comprueba que se lee como el borrador y que lo demás no cambió. La validación es propia y se prueba con los mismos casos que `config.rs`. Difiere del auxiliar a propósito en cinco cosas:

- Conserva el comentario que está sobre una clave reescrita (`toml_edit` lo borra).
- Al mover o quitar roles, las líneas en blanco y los comentarios separados por ellas se quedan donde están (el auxiliar los mueve con la tabla).
- Los roles escritos como `roles = [...]` siguen en línea (el auxiliar los convierte en `[[roles]]`).
- El archivo guardado conserva sus permisos. El de bloqueo se abre con `O_NOFOLLOW` y tiene que ser un archivo regular.
- En la sesión desde la que se edita cuenta toda terminal viva del crew con `crew.tab`, tenga o no `herdr.tab`.

**Decisión abierta:** los crews con memoria wiki. Hoy wooloo lee su tablero; si no se porta `frontmatter.rs`, pasan a no mostrar tablero. Propuesta: mantener la lectura (fase 3) y no ofrecer crear crews wiki.

## Opciones de Claude Code por rol

El formato ya admite `model`, `effort` y `fallback_model` en `[claude]` y `[roles.claude]`. Claude Code 2.1.346 ofrece además:

| Opción | Flag | En la v1 |
|---|---|---|
| modo de permisos | `--permission-mode` (`default`, `manual`, `acceptEdits`, `auto`, `plan`, `dontAsk`; `manual` se pasa como `default`) | sí; `bypassPermissions` excluido |
| herramientas | `--allowed-tools`, `--disallowed-tools`, `--tools` | sí; `--allowed-tools` cuenta como opción sensible |
| directorios | `--add-dir` | sí, sensible fuera del repositorio |
| agente | `--agent` (de `.claude/agents`) | sí |
| ajustes, MCP, agentes en línea, plugins | `--settings`, `--mcp-config`, `--agents`, `--plugin-dir` | **no**: pueden ejecutar código (hooks, servidores stdio) y probablemente se saltan la confianza de carpeta de Claude |

**Dónde se guardan.** herdr-crew rechaza claves desconocidas (`config.rs`), así que las nuevas van en un archivo hermano versionado, `.herdr/wooloo-crew.toml`, indexado por nombre de rol (`[roles.<nombre>]`, porque `crew.toml` usa `[[roles]]`). Renombrar un rol desde wooloo renombra su entrada. La revisión del manifiesto cubre los dos archivos. `herdr-crew up` ignora este archivo: el editor avisa de que, arrancado desde la CLI, un rol no tendrá esas restricciones.

**Formato.**

    [claude]                       # valores por defecto de todos los roles
    permission_mode = "plan"
    disallowed_tools = ["WebFetch"]

    [roles.dev]                    # un rol; una clave aquí sustituye a la de [claude]
    permission_mode = "acceptEdits"
    allowed_tools = ["Bash(git *)"]
    add_dir = ["../compartido"]

Claves: `permission_mode`, `allowed_tools`, `disallowed_tools`, `tools`, `add_dir`, `agent`. Una lista del rol reemplaza a la del proyecto, no se suma. Un rol que no está en `crew.toml` o una clave desconocida (también escrita con guiones: `allowed-tools`) es un error con línea y columna; así una errata no quita una restricción sin avisar. Se rechazan además `permission_mode = "bypassPermissions"` y las claves `dangerously_skip_permissions`, `settings`, `mcp_config`, `agents` y `plugin_dir`, y cualquier entrada que empiece por `-` (Claude la leería como otra opción), esté vacía, tenga caracteres de control o pase de 512 bytes, con un máximo de 64 por lista. `add_dir` se escribe absoluto o relativo al checkout del rol, sin `~`.

`permission_mode` admite `default` y `manual` como el modo por defecto de Claude: ambos pasan `--permission-mode default` y no son sensibles; sirven para que un rol vuelva al modo por defecto sobre un `[claude]` más permisivo. Sin la opción no se pasa flag, y entonces Claude toma el modo de `.claude/settings.json` del repositorio, que puede ser `acceptEdits`: la vista previa lo muestra como "Claude's configured default". Un `add_dir` con alguna parte que aún no existe (el worktree de un rol lo crea el arranque, y un enlace que venga en la rama base podría apuntar a cualquier sitio) es sensible con el motivo "does not exist yet; where it points is checked at start". Un `add_dir` que sigue sin existir cuando el worktree ya está creado pasa la comprobación del arranque, y Claude recibe un directorio que no existe.

Las opciones llegan a la línea de arranque después de `--model`, `--effort` y `--fallback-model` y antes del `--add-dir` del checkout principal que ya se añade a los roles en worktrees (que es del repositorio y no cuenta como sensible): `--permission-mode`, `--allowed-tools`, `--disallowed-tools`, `--tools`, `--add-dir`, `--agent`. Una instancia extra (`dev-2`) usa las del rol `dev`. Con el motor `helper` el archivo se ignora.

**Editor (fase 10, #337).** El editor de Crew escribe por rol y como valores por defecto del proyecto:

- En `.herdr/crew.toml`, solo con claves que herdr-crew acepta: `worktree`, `extra`, `start_message` (por rol y global), `common_prompt` y `model`, `effort` y `fallback_model` (en `[claude]` y `[roles.claude]`).
- En `.herdr/wooloo-crew.toml`: `permission_mode`, `allowed_tools`, `disallowed_tools`, `tools`, `add_dir` y `agent`, en `[claude]` y `[roles.<nombre>]`.

Los dos se editan sobre su texto (`CrewTOMLEdit`, sobre los rangos de bytes de `CrewTOML`): comentarios, orden y lo que el editor no toca quedan byte a byte; una clave que se quita pierde solo su línea, una tabla que queda sin claves se quita con su línea en blanco salvo que tenga comentarios, y una clave nueva va tras el último valor de su tabla. Una forma que no se puede editar sin adivinar (claves con puntos, una tabla ya escrita en línea que habría que reordenar) se rechaza con "edit the file by hand". El archivo hermano se crea solo cuando alguna opción tiene valor, con una cabecera que dice que herdr-crew no lo lee, y no se borra nunca. Lo escrito se vuelve a leer con el lector de la fase 9 y se rechaza si no dice exactamente lo que pidió el borrador. Un archivo hermano que ya tiene errores bloquea todo cambio de opciones y todo renombrado o eliminación de roles (sea cual sea el rol, con o sin entrada en el archivo): hay que arreglarlo primero; un guardado que no toca sus opciones ni los nombres de los roles sigue adelante.

Renombrar un rol renombra su `[roles.<nombre>]` y quitarlo quita su tabla (con los comentarios pegados encima). La revisión de un guardado, de una inspección y de un plan es una sola para los dos archivos: sin archivo hermano es la de siempre (FNV de `crew.toml`, la del helper); con él, la del texto de `crew.toml` seguido del archivo hermano. Guardar toma el bloqueo del proyecto, comprueba las dos y resuelve todo lo que puede rechazarse antes de escribir nada; escribe `crew.toml` primero y el hermano después. Si lo segundo falla (otro lo cambió, un enlace), **deshace lo primero**: vuelve a escribir `crew.toml` tal como estaba y avisa de que no se guardó nada ("Nothing was saved"), de modo que los nombres de los roles siguen coincidiendo con el archivo hermano y ningún rol puede arrancar con las opciones de otro (un intercambio de nombres o un nombre reutilizado por un rol nuevo no se distinguen de fuera). Mientras dura el guardado de los dos archivos existe `.herdr/wooloo-crew.saving`; un arranque (`CrewClaudeOptions.load`) se rechaza mientras exista. Se borra al terminar el guardado y al deshacerlo; si no se puede deshacer (por ejemplo, otro guardó `crew.toml` entretanto) se queda, el error lo dice, y ningún crew arranca hasta que un guardado termine bien. Cualquier cosa con ese nombre (enlace, directorio, archivo ilegible) cuenta como marca. El editor ofrece Guardar aunque no haya cambios mientras la marca exista (un guardado sin cambios la quita), y el aviso del arranque y el propio archivo dicen que, con los dos archivos ya correctos, se puede borrar a mano. Al deshacer un primer guardado solo se borra `crew.toml` si sigue siendo lo que se escribió; si no, se deja y se conserva la marca. Un `crew.toml` que no existía se borra al deshacer. Un archivo hermano que es un enlace, no es regular o no es UTF-8 se ve como "ilegible": el editor no lo toca y la revisión lo refleja.

Guardar no acepta nada: las opciones sensibles siguen pidiendo la confirmación de la fase 9 en el siguiente arranque. Cambiar `worktree` o `extra` de un rol con terminal viva no se veta (herdr-crew tampoco): la terminal sigue como está hasta que se reinicie el rol.

**Reanudación.** En herdr-core el auxiliar ya reanuda con las opciones del rol (`claude --resume <id> -n … --append-system-prompt-file … --model …`); el problema de "reanudar sin flags" es del servidor TUI. Lo que falta comprobar en vivo es qué se aplica al reanudar con el prompt grabado: `--model`, `--effort` y `--permission-mode` deberían aplicarse; un prompt cambiado no, y la vista previa debe decir que hace falta una conversación nueva.

## Disponibilidad de `claude` (fase 11, #338, primera parte)

`CrewClaudeAvailability` dice si `claude` está listo para un crew nativo y lo muestra en el plan. Todo corre en `BlockingWork`, desde `/`, con plazos y salida acotada (256 KB); no registra nada salvo la etiqueta, el estado y los bytes de las métricas de procesos. De `claude auth status --json` solo se decodifica el booleano `loggedIn`: ni correo, ni organización, ni plan se leen, guardan ni muestran.

- **Dónde está `claude`.** La PATH de la app y, después, `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`, `/usr/local/bin`, `$NPM_CONFIG_PREFIX/bin` y `~/.npm-global/bin`. Si no aparece, una sola llamada a `"$SHELL" -i -l -c 'command -v claude > "$WOOLOO_CLAUDE_ANSWER"'` (hasta unos 7 s: un shell interactivo ignora SIGTERM y lo para el SIGKILL 2 s después del plazo de 5 s; desde `/`, sin entrada), porque las terminales de los roles corren el shell de login interactivo y leen `.zshrc` (nvm, npm). La salida del shell se descarta y la respuesta va a un archivo dentro de una carpeta privada creada para la ocasión (`mkdtemp`, 0700) cuya ruta llega por el entorno (`$WOOLOO_CLAUDE_ANSWER` lo expanden sh, bash, zsh y fish; fish no tiene `$1`) y que el propio shell crea, de modo que un `noclobber` de su `.zshrc` no se aplica. Se lee sin seguir enlaces y con un tope de 4 KB, y la carpeta se borra después. Así, un proceso en segundo plano que deje un perfil no retiene la salida del shell, y lo que imprima un perfil o un `.zlogout` no puede confundirse con la respuesta. El archivo se lee tras la salida o el corte por plazo; su primera línea tiene que ser una ruta absoluta a un archivo ejecutable llamado `claude` (un alias, una ruta relativa u otro nombre no valen). El shell no recibe un grupo de procesos propio (cambiaría el ejecutor que comparten otros usos): lo que un perfil deje en segundo plano sigue vivo, como en una terminal de rol. Sin resultado: «falta».
- **Versión.** `claude --version` (5 s); se toma el semver inicial de la primera línea. Lo que no se pueda leer es «desconocida», no un error. El mínimo es una constante, `minimumVersion = 2.1.69`, tomada del CHANGELOG oficial de Claude Code: desde esa versión `--append-system-prompt-file` funciona en modo interactivo. Es un suelo: una versión posterior puede carecer de una opción, y eso lo dice `--help`. No se prueba `--append-system-prompt-file` con `claude -p`: una versión futura podría leer el archivo de forma diferida y enviar un prompt de verdad; el suelo de versión es lo único que lo cubre.
- **Opciones.** `claude --help` (5 s) se lee por palabras completas (`--effort` no es `--effort-level`; `-n` vale por `--name`). Solo cuentan las que las líneas de este crew usan: siempre `--session-id`, `--resume` y `--name`, más las de `agentArguments` (`--model`, `--effort`, `--fallback-model`, `--permission-mode`, `--allowed-tools`, `--disallowed-tools`, `--tools`, `--add-dir`, `--agent`), según el manifiesto y `wooloo-crew.toml` (`--add-dir` se cuenta para los roles en worktree aunque falte el skill). Una ayuda ilegible es «desconocida».
- **Sesión.** `claude auth status --json` (30 s: el CHANGELOG cuenta cierres de sesión cuando un comando corto termina en medio de la renovación del token). Sale con código distinto de cero al estar cerrada la sesión: el código no importa, solo `loggedIn`. Un JSON sin ese booleano, o que no es JSON, es «desconocida». Solo se ejecuta al abrir el asistente, para un plan (desde la caché) o a petición; no hay sondeo periódico.
- **Caché.** `CrewClaudeAvailability.current` guarda el resultado durante la ejecución de la app; las llamadas simultáneas comparten una sola comprobación; pedir la sesión después de un resultado sin sesión solo ejecuta esa comprobación. «Comprobar de nuevo» (`checkAgain`) descarta la caché.
- **En el plan.** Un plan nunca espera la comprobación de la sesión (`forPreview`): usa lo que haya en caché; sin caché, comprueba versión y opciones (5 s cada una) y lanza la de la sesión en segundo plano, una vez, para el siguiente plan, sin mostrar ningún aviso de sesión. Del resultado de la comprobación de sesión en segundo plano solo se toma `loggedIn`, y solo si lo que hay en caché sigue siendo la misma `claude` (una ruta distinta, por ejemplo tras volver a mirar un problema, lo descarta); si no trajo sesión, el siguiente plan la lanza de nuevo. Un problema que ya tenía más de un minuto (falta, versión baja, opción ausente) se vuelve a mirar antes de mostrarse, porque el plan no tiene un botón para comprobar de nuevo. Los avisos (`falta claude`, versión por debajo del suelo, opción ausente, sesión cerrada) se añaden a `warnings` de la respuesta del plan **después** de que el planificador calcule su token (`CoreSessionBackend.nativeCrew`, `.plan`): no forman parte del token, y un arranque no los lee ni los recalcula, así que no pueden hacer que el plan y el arranque discrepen. Ninguno bloquea Start. Los estados «desconocido» no son avisos del plan; los muestra la fila del asistente.
- **Límites.** Solo se ve la PATH de la app, las carpetas habituales y la PATH del shell de login; una `claude` solo accesible de otro modo sale como «falta». La lectura de `--help` es textual y no demuestra que una opción funcione. Los formatos reales de `--version`, `--help` y `auth status --json` se comprueban a mano en la lista de #334.

## Ideas de otras apps que aplican

De Orca, Vibe Kanban, Conductor y Emdash:

- **Pedido frente a efectivo:** la vista previa muestra cada opción con su origen y la línea de arranque resultante.
- **Disponibilidad:** `claude` no encontrado, versión, sesión iniciada, y prueba de los flags que usa el arranque (`--append-system-prompt-file` no aparece en `claude --help`).
- **Catálogo de modelos** con alias y nombre libre; perfiles `economy`, `balanced`, `quality` por función del rol.
- **Misma tarea, varias instancias:** `extra = true` con worktrees para comparar `dev-2` y `dev-3`.
- **No copiar** el interruptor Manual/Auto/Yolo de Orca, que equivale a `--dangerously-skip-permissions`.

## Seguridad

Un manifiesto de un repositorio ajeno decide prompts, permisos, herramientas y directorios. wooloo:

- Pide confirmar las opciones sensibles antes del primer arranque y cada vez que cambian (fase 9). Son sensibles `permission_mode = "acceptEdits"` y `"auto"`, cualquier `allowed_tools` no vacío, `add_dir` fuera del repositorio y `agent`. Un `add_dir` es interior si su ruta real (resueltos enlaces simbólicos y `..`) es la raíz del repositorio, su directorio de worktrees o está dentro; un enlace que sale del repositorio, una ruta que no se puede resolver o un directorio de nombre parecido (`/repo-dos`) cuentan como exteriores. `agent` es sensible porque ejecuta `.claude/agents/<nombre>.md` del repositorio, con sus herramientas y permisos: la huella cubre el nombre, no el archivo, y la vista previa lo dice.
- **Huella.** SHA-256 de las opciones efectivas de todos los roles (JSON canónico, `add_dir` ya resuelto); no se usa FNV porque quien escribe el repositorio podría fabricar una colisión. Es `nil` sin opciones, y entonces el token de vista previa es el de siempre. Con opciones se añade al token, de modo que un arranque con un plan de otro estado de los archivos se rechaza ("The crew plan changed").
- **Registro por Mac.** `Application Support/wooloo/crew/accepted-claude-options/<crew>.json` (directorio 0700, archivo 0600, escritura atómica, sin seguir enlaces): `{"version":1,"root":…,"fingerprint":…,"accepted":…}`. Guarda solo la última huella aceptada de cada crew. Un arranque cuyas opciones no tienen nada sensible borra la entrada, de modo que volver a unas opciones aceptadas antes también pregunta.
- **Vista previa y arranque.** El plan muestra cada opción de cada rol con su origen (proyecto, rol, valor por defecto de Claude) y marca las sensibles con su motivo; si la huella no está aceptada, el botón de arrancar espera a una casilla de confirmación. El arranque nativo recibe la huella confirmada y se rechaza si hay opciones sensibles sin aceptar, si lo confirmado no es la huella actual o si no trae el token de vista previa (cualquier crew con opciones lo exige). Solo entonces registra la aceptación y arranca. Si luego el arranque falla, la aceptación se conserva: la persona confirmó esas opciones. La comprobación se hace dentro de `CrewLauncher.start`, con el bloqueo del proyecto y sobre las mismas opciones con las que se calculó el token (la capa nativa de Crew la repite antes de reclamar el crew para el Space, solo para negarse antes). Justo antes de escribir la línea de cada rol, también al reanudar, el arranque vuelve a resolver sus `add_dir`: si el worktree ya existe y un enlace de la rama base los desvió, el rol no arranca y el error lo dice. El registro es del usuario del sistema, no de wooloo: cualquier proceso del mismo usuario, incluido un agente del crew con permiso para ejecutar Bash, podría escribir un registro de aceptación.
- La revisión que devuelve la inspección, el plan y un guardado cubre `crew.toml` y el archivo hermano (fase 10); sin el segundo es la de `crew.toml`. El token del plan cubre los dos archivos, como antes.
- No ofrece `bypassPermissions`, `--dangerously-skip-permissions`, `--settings`, `--mcp-config`, `--agents` ni `--plugin-dir` desde el repositorio.
- Escribe sin seguir symlinks, pasa argumentos como arreglo y cita con `WorkspaceFiles.quote` lo que va a una terminal.
- Ejecuta `git fetch` con `GIT_TERMINAL_PROMPT=0` y tiempo límite; sin red usa la referencia local conocida.

## Pruebas y distribución

Herramientas de la fase 0 (#327):

- `scripts/crew-fixtures.py` ejecuta el auxiliar fijado sin agentes, contra `scripts/crew-contract/fake_hc.py` (el `hc` simulado de las pruebas de herdr-crew), y guarda en `woolooTests/Fixtures/Crew/` respuestas, llamadas a `hc`, archivos escritos y diagnósticos. `--check` compara una ejecución nueva con los fixtures: es la prueba de contrato contra el auxiliar actual. `CrewContractTests` sujeta el lado Swift a esos fixtures.
- `FakeCore` simula `terminal.get` (con `pid`, `foreground`, `status`, `status_ms`), `terminal.send` (con `if`) y un agente que arranca al escribir su línea en una shell (`tracksShells`, `agentApps`, `lostConversations`).
- `scripts/crew-contract/fake-claude` reemplaza a Claude en una terminal real de herdr-core: registra argumentos y líneas recibidas y reporta su estado por OSC 7501.


- Fixtures dorados (planes, prompts, esquema, aceptados y rechazados del manifiesto) generados con el auxiliar actual, para comparar.
- `FakeCoreServer` ampliado con `foreground`, `status_ms` y `send --if`, y un `claude` falso que emite estado OSC. Lo que depende de agentes reales va en una lista de comprobación manual (`needs-mac`).
- La CLI se compila universal y autocontenida (sin frameworks por `@rpath`) porque se copia a Application Support. `sign-release.sh`, `release.yml` y `check-crew-package.sh` tienen hoy los nombres del auxiliar escritos.
- `THIRD_PARTY_NOTICES.txt` no incluye hoy herdr-crew ni sus crates, aunque se empaquetan: corregirlo ya, y al terminar dejar una entrada "portado a Swift" (MIT), como la de herdr-app.

## La CLI `wooloo-crew`

Target propio (`wooloo-crew/`) que comparte con la app la lectura del manifiesto, el cliente de core y la mensajería (`wooloo/CrewMessaging.swift`, `CrewSendRecord.swift`, `CrewProjectLock.swift`, `CrewRoot.swift`). Va en `Contents/Helpers` y se instala por digest con `CrewRuntime.executable(…, name: "wooloo-crew")`; nadie la instala hasta el arranque nativo (fase 6).

    wooloo-crew --root PROYECTO peer ROL
    wooloo-crew --root PROYECTO send ROL TOKEN   # mensaje por stdin

`wooloo-peer` y `wooloo-send` son alias. Responde el mismo JSON que el auxiliar y comparte con él `herdr-crew.lock` y `herdr-crew-send.json`. Habla con core por `hc connect --session $HC_SESSION`, sin usar `hc ls/get/send`.

Comportamiento de `terminal.send` en el código de herdr-core 0.1.21, 0.1.22 y 0.1.23 (leído, no medido contra un agente real):

- `if` solo admite `idle` o `working`; si el estado es otro responde `status_mismatch`, y `blocked` si el programa espera una decisión. En ambos casos no escribe nada.
- Pega el texto y pulsa Enter después de que la persona deje de teclear (~3 s; hasta 60 s con un borrador sin enviar).
- **Diferencia con el auxiliar (#354).** Claude deja el estado `done` al acabar cada turno y core lo mantiene hasta el siguiente, así que un rol que espera en su prompt casi siempre está en `done`. El auxiliar (`wooloo_messaging.rs`) solo lo acepta al descubrir y rechaza el envío con "Unknown recipient state". La CLI nativa también lo acepta al enviar. Como `if` solo admite `idle` o `working`, a un destinatario en `done` se le envía sin `if`: core rechaza un programa `blocked` aunque no haya `if` (`input.rs`, antes de comprobarlo), de modo que un rol que pasó a `blocked` entre el descubrimiento y el envío sigue sin recibir texto, y uno que pasó a `working` lo recibe, como un `working` conocido. `blocked` y los estados desconocidos se siguen rechazando. Comprobado en el código de herdr-core 0.1.23 (el comportamiento documentado para 0.1.21 y 0.1.22 es el mismo). El auxiliar no se toca: se retira en la fase 12.
- Con `caller` de una terminal, core envuelve el texto en `<hc from="…">`. La CLI no lo pasa, para que el marco llegue como lo escribe el auxiliar.

## Propuesta de épica

Cada fase es una PR. Entre paréntesis, de qué depende.

0. **Contrato v1 y dobles de prueba.** Fixtures dorados, `claude` falso, `FakeCoreServer` ampliado, y avisos de terceros corregidos. *Aceptación:* las pruebas de contrato pasan contra el auxiliar actual.
1. **Parser y validación del manifiesto** (0). *Aceptación:* los mismos manifiestos se aceptan y rechazan, con la misma línea y columna.
2. **Editor de ida y vuelta, bloqueo compartido y escritura segura** (1). *Aceptación:* el diff solo toca lo editado; con el bloqueo de herdr-crew tomado, guardar espera y luego falla.
3. **Tablero: esquema, siembra y validación, JSON y wiki** (1). *Aceptación:* esquema idéntico byte a byte y los mismos errores.
4. **Planificador, token de vista previa y transición** (1, 3). *Aceptación:* los planes coinciden con los fixtures.
5. **CLI `wooloo-crew`** (0, 1). *Aceptación:* la sintaxis antigua y la nueva resuelven el mismo destinatario y comparten el registro anti-bucle.
6. **Arranque nativo detrás de un ajuste** (2, 4, 5). *Aceptación:* con core y `claude` falsos, arrancar, repetir sin duplicar y reanudar; las sesiones nuevas se llaman `<rol>` y las adoptadas conservan su nombre.
7. **Validación en vivo** (6). *Aceptación:* lista comprobada en un Mac: reanudar con `--model` y `--permission-mode`, prompt grabado, diálogo de confianza en un worktree nuevo, mensaje entre dos roles.
8. **Adopción** (6). *Aceptación:* un crew arrancado por la versión anterior se reanuda y su prompt antiguo sigue enviando mensajes (ver "Adopción").
9. **Opciones sensibles y confirmación** (4). *Aceptación:* cambiar `permission_mode` o `allowed_tools` obliga a confirmar antes del siguiente arranque.
10. **Editor de opciones de Claude y archivo hermano** (2, 9). *Aceptación:* `crew.toml` solo contiene claves que herdr-crew admite y la vista previa muestra la línea efectiva de cada rol.
11. **Asistente nativo y disponibilidad de Claude** (10). *Aceptación:* crear un crew `review` sin terminal y ver los avisos de `claude` ausente o antiguo.
12. **Retirada del auxiliar** (7, 8, 11 y una release con el motor nativo por defecto). *Aceptación:* el bundle no contiene `Helpers/herdr-crew*`, firma y release actualizadas, avisos regenerados.

**Un crew nuevo sobre un archivo hermano que ya existe.** Inspeccionar un proyecto sin `crew.toml` devuelve también los valores de `[claude]` del archivo hermano (los roles que nombre son un error que arreglar a mano, porque aún no hay roles) y una revisión que cubre el archivo (sin archivo sigue siendo nula): el primer guardado conserva el archivo byte a byte salvo lo que el borrador cambie, y detecta que cambió desde la inspección. La respuesta de un guardado lleva el archivo hermano tal como se lee (`missing`, `text` o `unreadable`), así que un enlace o un archivo que no es UTF-8 sigue dando su aviso tras guardar.

## Editor: pantallas, perfiles y vista previa (fase 10, #337, segunda parte)

**Pantallas.** La lista de roles empieza con "Crew defaults": los valores del proyecto (`model`, `effort`, `fallback_model` de `[claude]` en `crew.toml`; `permission_mode`, `allowed_tools`, `disallowed_tools`, `tools`, `add_dir`, `agent` de `[claude]` del archivo hermano), el mensaje de arranque y las instrucciones comunes. Cada rol tiene dos páginas, Instructions y Options: Options reúne worktree, instancias extra, mensaje de arranque (heredar, ninguno, propio) y las mismas opciones de Claude, que sustituyen a las del crew. En cada fila una lista sin marcar hereda; marcada, sustituye la lista del nivel de arriba. No hay `bypassPermissions` entre los modos, las entradas de las listas se validan al teclearlas (las mismas reglas que el lector de la fase 9) y no se puede añadir una clave libre. Con el motor del auxiliar los campos nuevos no se editan (solo se ve una nota): el auxiliar no los guarda. Con un archivo hermano con errores, las opciones que viven en él se ven pero no se editan.

**Avisos.** "herdr-crew ignora `.herdr/wooloo-crew.toml`" sale solo cuando el archivo hermano tiene contenido o el borrador lo crearía. "Las opciones sensibles siguen pidiendo confirmación en el próximo arranque; guardar nunca las acepta" sale siempre. Las opciones sensibles muestran el motivo de la clasificación de la fase 9 (no se duplica la regla: la vista previa usa `CrewClaudeOptions.make`).

**Perfiles** (`CrewModelProfile.all`, una sola tabla; es lo único que nombra modelos). Escriben solo `model`, `effort` y `fallback_model`, nunca otra opción ni un nombre guardado: son valores normales de `crew.toml`, y la pantalla muestra el perfil cuyos valores coinciden con los del borrador, o "Custom".

| perfil | coordinador (el que escribe el tablero) | resto de roles |
|---|---|---|
| economy | sonnet, low, respaldo haiku | haiku, low, sin respaldo |
| balanced | opus, medium, respaldo sonnet | sonnet, medium, respaldo haiku |
| quality | opus, high, respaldo sonnet | opus, high, respaldo sonnet |

Aplicar uno pone los valores del "resto" en `[claude]` y los del coordinador como valores propios del rol que escribe el tablero (nada si son iguales). Un rol con modelo propio (no escrito por un perfil) lo conserva salvo que se marque "Also replace the model options of …". El catálogo ofrece los alias `opus`, `sonnet`, `haiku`, `opusplan`, `sonnet[1m]` y `opus[1m]` y acepta cualquier otro nombre; los esfuerzos son los de `CrewManifest.ClaudeOptions.efforts`.

**Vista previa ("What it starts with").** `CoreSessionBackend.crewOptionsPreview` (solo con el motor nativo) renderiza el borrador sobre los archivos actuales como lo haría un guardado, relee el archivo hermano con el lector de la fase 9 y, por cada rol de Claude, construye los argumentos con `CrewPlanner.agentArguments` y la línea con `CrewLauncher.Run.launchLine`: la misma ruta que un arranque, sin copia. Muestra cada opción con su origen (rol, crew, el valor por defecto de Claude) y la línea que se teclearía; el id de la conversación es un marcador. Supone que la skill no está instalada (no cambia las opciones de Claude). `CrewPlanner.promptPath` pasó de `private` a interno para esto.

## Asistente nativo: presets, manifiesto y `.gitignore` (fase 11, #338, segunda parte)

**Presets** (`CrewPreset`, `CrewPresets.swift`). Los cuatro de `herdr-crew init` (`solo`, `review`, `parallel`, `research`) con sus roles, las responsabilidades, la frase de informe y de aislamiento de cada prompt y la línea de flujo de `common_prompt`, portados del `init.rs` del auxiliar fijado (ea24198; el 0.17.0 no cambia `init.rs`, `models.rs` ni `git.rs`). `CrewInitManifest.inheritText` escribe el manifiesto como `init --yes --models inherit`; `CrewInitManifestTests` lo compara byte a byte con lo que el auxiliar escribió en `woolooTests/Fixtures/CrewInit/init-*` (30 casos, en una carpeta aparte porque `CrewContractTests` lista las de `Crew/`: presets, con y sin remoto, bases con comillas y Unicode, base por defecto, `.gitignore` de cada forma). Regenerar con `scripts/crew-fixtures.py --only init` (`--check --only init` lo compara con el auxiliar). Lo único que difiere es la primera línea del encabezado: "Generated by wooloo (…)" en lugar de "Generated by herdr-crew init (…)"; las dos de enlaces se conservan.

**Modelos.** Inherit no escribe nada; economy, balanced y quality son los perfiles de la fase 10 aplicados con `CrewModelProfile.apply` y el mismo escritor del editor, así que el crew creado se muestra con su perfil, no como "Custom". No se portan las tablas por función del auxiliar. Todas las claves son de `crew.toml` (no hace falta archivo hermano); el asistente nunca crea opciones sensibles.

**Escritura** (`CrewSetupWriter`). Bajo el candado del proyecto: refusa si ya hay `crew.toml` o un `wooloo-crew.toml` sin crew, escribe `crew.toml` con `replace` atómico sin symlinks (`CrewManifestStore.write`, extraído de `saveBlocking`, escribe uno o dos archivos con la misma marca de guardado inacabado) y después `.gitignore`. Si `.gitignore` falla (no es un archivo normal, no es UTF-8, cambió), el crew queda creado y el resultado dice "Created .herdr/crew.toml, but could not update .gitignore: … Add the generated-file rules by hand", como el auxiliar. `.gitignore` se reemplaza atómicamente (inodo nuevo, mismos permisos que tenía; uno nuevo se crea con 0644), el auxiliar lo añade en sitio.

**`.gitignore`** (`CrewIgnoreRules`). Port de `ignore_check`: una consulta `git check-ignore --no-index --verbose --non-matching --stdin -z` por las rutas de muestra de cada regla; solo cuentan las reglas de `.gitignore` compartidos (los `.gitignore` anidados, si están versionados; no `.git/info/exclude` ni el global); una negación que nombra la misma ruta cuenta como decisión del equipo; sin respuesta de Git, solo líneas exactas. Se añade un único bloque "# Generated crew files" al final, sin tocar ni reordenar las líneas del usuario. Avisa si una regla existente ignora `crew.toml`.

**Base de los worktrees** (`CrewWorktreeBase`). `default_base`, `validate_base`, `knows_base` y `has_remote` del auxiliar, sin red.

## Asistente nativo: pantalla y rutas (fase 11, #338, tercera parte)

**Ruta.** `CrewEngine.bringUpRoute` devuelve `.nativeAssistant` para un proyecto sin `crew.toml` con el motor integrado (el asistente propio, dentro de la hoja de Crew), y `.setupAssistant` con el motor del auxiliar (el de `herdr-crew up`, en una terminal). Bring Crew Up y "Set Up Crew" abren la misma hoja, que muestra el asistente; el botón "Open Setup Assistant…" del pie solo existe con el auxiliar.

**Pantalla** (`CrewSetupAssistantView`, estado en `CrewSetupModel` y reglas en `CrewSetupForm`, que se prueban sin vista). Una sola página con desplazamiento: flujo (los cuatro presets con la descripción del auxiliar y sus roles; por defecto Solo), nombre (se sugiere del nombre de la carpeta, validado como el auxiliar), dónde trabajan los roles (solo review y parallel; review con worktrees por defecto solo si el proyecto tiene un remoto y una rama sugerida, parallel siempre con worktrees; la base se comprueba con Git sin red tras una pausa y una base que no está entre las ramas descargadas pide "Use it anyway"), modelos (Inherit o los perfiles de la fase 10, balanced por defecto) y `.gitignore` (activado). Debajo, "Review": la fila de `claude`, la nota de confianza si habrá worktrees, avisos de `.gitignore` y los dos archivos que se escribirían. El asistente dice que otros agentes, topologías en árbol y memoria wiki necesitan el motor del auxiliar. Nunca ofrece opciones sensibles ni crea `wooloo-crew.toml`.

**Botones.** "Create Crew" escribe y vuelve a leer el crew (el editor de roles). "Create and Preview Start…" además abre el plan, con sus confirmaciones (fase 9): el arranque sigue siendo el botón del plan. Si `.gitignore` no se pudo actualizar, el mensaje lo dice después de crear. "Define Roles Manually…" abre el editor con un crew vacío, como antes.

**Disponibilidad de Claude** (`CrewClaudeAvailability`, fase 11 parte 1). La fila usa `current()` al abrir (espera la comprobación de sesión y calienta la caché) y "Check Again" usa `checkAgain()`. Los avisos del plan salen de `warnings(report)`; la fila muestra además lo que no se pudo saber. Los flags exigidos son los de cada línea de arranque más `--model`, `--effort` y `--fallback-model` si hay perfil. Ninguno bloquea Create: el plan y la terminal lo repiten.

**Nota de confianza.** Claude Code pregunta si se confía en cada carpeta nueva la primera vez, y cada worktree lo es. La nota sale en el asistente cuando habrá worktrees y en el plan cuando tiene pasos de checkout (los worktrees por crear); no se lee `~/.claude.json`.

**Ajustes de la revisión (#363).** Un fallo de "Create" se borra cuando cambia el formulario; si el fallo es que `crew.toml` ya existe (`CrewSetupWriter.AlreadyExists`, otra ventana lo creó), la hoja vuelve a leer el proyecto y sigue. La vista previa espera 350 ms como la comprobación de la base. Los flags que exige `claude` salen de los archivos de la vista previa con `CrewClaudeAvailability.requiredFlags(manifest:options:)`, la misma función del plan (con worktrees cuenta `--add-dir`), de modo que asistente y plan coinciden. `load()` conserva lo que la persona escribió antes de que llegara el proyecto. El aviso posterior a crear (`CrewSetupWords.outcome`) se añade a lo que dijo la relectura o el plan, no lo sustituye. La página de un Space desconectado ya no manda al asistente del auxiliar.

## Editor: ajustes de la segunda validación en vivo (#370)

- **Herramientas del crew.** Un rol habla con el crew con las herramientas `SendMessage` y `ListAgents`, o con Bash ejecutando `wooloo-crew send`. El editor (bajo "Tools") y el plan (bajo las opciones de cada rol) avisan cuando las opciones efectivas del rol, las del crew con las del rol encima, dejan fuera alguna de las dos: una lista `tools` que no las nombra (con `tools = []`, que pasa `--tools ""`, faltan las dos; `"default"` las incluye) o una `disallowed_tools` que las nombra. El aviso es solo informativo: no impide guardar ni arrancar, y dice que el rol aún puede usar `wooloo-crew send` si Bash está permitido (`CrewOptionsText.crewToolsWarning`).
- **`acceptEdits` y `wooloo-crew`.** Con `permission_mode = "acceptEdits"`, Claude pregunta la primera vez que el rol ejecuta `wooloo-crew` (con `auto` no pregunta); se responde en el terminal del rol. El editor lo dice bajo el modo. Una entrada `Bash(<ruta> *)` en `allowed_tools` lo evitaría, pero no se sugiere en el editor: la ruta de `wooloo-crew` incluye el hash del ejecutable (`~/Library/Application Support/wooloo/runtime/crew/<hash>/wooloo-crew`) y cambia con cada versión de wooloo, así que una entrada fija dejaría de valer tras actualizar, y `allowed_tools` además se confirma antes de arrancar. Quien la quiera debe repasarla tras cada actualización.
- **Archivo hermano.** Los errores de `.herdr/wooloo-crew.toml` (no se lee, o un cambio se rechaza) salen arriba de la página de opciones, no solo en la vista previa del final. Cuando el archivo es un enlace simbólico, el motivo no repite la ruta tras el nombre del archivo.
- **Campos.** Modelo, modelo alternativo, esfuerzo, modo de permisos y agente tienen su etiqueta; el error del modelo alternativo sale junto al campo.
- **Hoja.** Se puede redimensionar (la hoja marca su ventana como redimensionable además del control de la esquina) y abre en 860 × 600. La vista previa de la línea de arranque se rehace al instalar la skill, de modo que muestra el `--add-dir` sin recargar. El roster de la barra lateral lee el manifiesto guardado también mientras el editor está abierto, así que sigue a Save.
