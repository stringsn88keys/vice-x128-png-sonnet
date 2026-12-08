# vice-x128-png-sonnet

Draws a PNG on an emulated Commodore 128 (VICE `x128`) in BASIC 7.0 `GRAPHIC 3` multicolor
(160x200, 4 colours per 4x8 cell) using `COLOR`/`DRAW`, streamed over the user-port RS232
which VICE maps to a TCP socket.

```
pwsh .\Send-PngToC128.ps1 -Png .\baboon.png [-ViceRoot E:\Emu\GTK3VICE-3.10-win64] [-Port 25232] [-Baud 1200] [-NoWarp] [-NoLaunch] [-PreviewOnly]
```

## Comparison

| Original PNG | VICE x128 output |
|---|---|
| <img src="baboon.png" width="384"> | <img src="vice-output.png" width="384"> |

`baboon.c128.png` is the script's own preview of the quantized image.
