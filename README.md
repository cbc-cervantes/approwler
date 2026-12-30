<p align="center"><img src="Icon/icon.png" width="128" alt="Ícono de Approwler"></p>

# Approwler

App de barra de menús para macOS que envía el audio de **una sola app** a una bocina Sonos. El resto del sonido se queda en la Mac.

Nació para escuchar Apple Music, con AutoMix, en una Sonos Play:1, que no es compatible con AirPlay 2.

## Qué hace

- Captura solo la app que elijas y la silencia en la Mac mientras suena en la bocina.
- Conserva AutoMix, porque la mezcla se hace en la Mac antes de enviar el audio.
- Muestra la canción actual de Música o Spotify, con portada, controles y barra de progreso.
- Controla el volumen de la bocina.
- Se reconecta sola si falla la red, se reinicia la bocina o la Mac sale de reposo.
- Sigue en la barra de menús al cerrar la ventana.

## Requisitos

- Mac con Apple Silicon y macOS 14.4 o posterior.
- Xcode o sus herramientas de línea de comandos, para compilar.
- Una bocina Sonos en la misma red.

También detecta otras bocinas UPnP/DLNA que acepten WAV, pero solo se ha probado con una Sonos Play:1.

## Instalación

```sh
./build.sh
rm -rf /Applications/Approwler.app
mv Approwler.app /Applications/
open /Applications/Approwler.app
```

Para actualizar, elige antes **Salir de Approwler** en el menú.

## Uso

1. En Música, deja **la Mac** como salida de AirPlay.
2. Haz clic en las garras de la barra de menús y elige la app.
3. Activa el interruptor de tu bocina.

Las garras se ven atenuadas cuando no hay conexión y a todo color cuando está sonando. Para cerrar la app por completo usa **Salir de Approwler**; con ⌘Q solo se oculta.

### Permisos

| Permiso | Para qué |
|---|---|
| Grabación de audio del sistema | Capturar la app elegida |
| Red local | Encontrar la bocina y enviarle el audio |
| Automatización | Mostrar y controlar la canción de Música o Spotify |

## Limitaciones

- Hay un par de segundos de retraso, así que no sirve para video.
- Reproduce en una bocina o grupo de Sonos a la vez.
- El formato WAV tiene un tamaño máximo: tras unas 6 horas seguidas hay una pausa breve mientras se reconecta.

## Cómo funciona

```
App → captura (Core Audio) → WAV por HTTP → bocina (UPnP)
```

| Archivo | Contenido |
|---|---|
| `Sources/AppCapture.swift` | Captura del audio de una app |
| `Sources/StreamServer.swift` | Servidor HTTP que entrega el WAV |
| `Sources/Speakers.swift` | Búsqueda y control de bocinas |
| `Sources/Model.swift` | Estado de la app, sesión y reconexión |
| `Sources/NowPlaying.swift` | Canción actual y controles |
| `Sources/ApprowlerApp.swift` | Interfaz, barra de menús y Dock |
| `Sources/MenuIcon.swift` | Ícono de la barra de menús |
| `Icon/make-icon.swift` | Dibuja el ícono: `swift Icon/make-icon.swift` |

El audio se ofrece en una dirección aleatoria, sin cifrar y solo mientras hay una bocina conectada.

## Si algo falla

- **No aparece la bocina:** revisa que la Mac esté en la misma red y el permiso de **Red local** en Configuración del Sistema.
- **La bocina no empieza a sonar:** permite a Approwler en el firewall de macOS.
- **AutoMix no funciona:** confirma que la salida en Música sea la Mac y no una bocina AirPlay.
- **Otro problema:** el registro está en `~/Library/Logs/Approwler.log`.
