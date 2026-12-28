![HyperPanel server](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/server.png)

[← Все компоненты](https://github.com/ArtyomMedved/HyperPanel#readme)　 /　 [HyperPanel Client для Mac](https://github.com/ArtyomMedved/HyperPanel-Client#readme)

Установите эту часть на ПК, где будут работать виртуальные машины. После установки подключитесь с Mac по адресу, который покажет сервер.

<a href="https://github.com/ArtyomMedved/HyperPanel-Server/releases/download/v0.3.0-beta.1/HyperPanel-Server-0.3.0-beta.1-Windows-x64.zip"><img width="52%" src="https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/win.png" alt="Скачать HyperPanel Server для Windows"></a>

[Контрольная сумма SHA-256](https://github.com/ArtyomMedved/HyperPanel-Server/releases/download/v0.3.0-beta.1/HyperPanel-Server-0.3.0-beta.1-Windows-x64.zip.sha256)　·　[Все версии](https://github.com/ArtyomMedved/HyperPanel-Server/releases)

> **0.3.0-beta.1** · Только для новой установки на тестовом хосте. Полный цикл установки Windows ещё не проверен.

**Обзор хоста**

![Обзор хоста](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/host.png)

## Подготовка
Бета рассчитана на чистую установку на тестовом хосте. Служба получает права группы администраторов Hyper-V и видит существующие ВМ. Сделай резервную копию. Установка поверх старой версии, миграция и автоматический откат не поддерживаются.

- Windows 11 Pro x64 с включённым Hyper-V, модулем PowerShell и компилятором .NET Framework 4.x.
- Системные установки PowerShell 7.4+, Node.js 24+ и Tailscale в стандартных папках Program Files. Переносная копия PowerShell в профиле пользователя не подходит для службы.
- Войди в Tailscale на хосте без тегов. Нужны MagicDNS, HTTPS и разрешение на Serve. Клиент должен принадлежать тому же владельцу.
- Локальный фиксированный диск NTFS, свободные порты 5187, 5188 и 5191.

## Установка
Скачай Windows ZIP и .sha256 из [Releases](https://github.com/ArtyomMedved/HyperPanel-Server/releases). В PowerShell 7 проверь архив перед распаковкой.

```powershell
$file = 'HyperPanel-Server-0.3.0-beta.1-Windows-x64.zip'
if ((Get-FileHash $file -Algorithm SHA256).Hash -ne ((Get-Content "$file.sha256" -Raw) -split '\s+')[0]) { throw 'SHA256 mismatch' }
Expand-Archive $file -DestinationPath .\HyperPanelBeta
Set-Location .\HyperPanelBeta
.\Install.ps1 -CheckOnly -Drive D
```

Выбери существующий диск в обеих командах. Без -Drive используется C. После успешной проверки открой папку распаковки в PowerShell 7 от имени администратора и выполни

```powershell
.\Install.ps1 -Drive D
```

Для управления рабочим столом добавь к этой же команде -Desktop. Агент запускается в интерактивном сеансе установившего пользователя. Для WebRTC с NVIDIA NVENC дополнительно укажи -FFmpeg 'C:\Tools\ffmpeg.exe' со своей сборкой FFmpeg с ddagrab и h264_nvenc. Этот параметр создаёт правило UDP 52100–52115 на интерфейсе Tailscale. FFmpeg в комплект не входит.

Подтверди INSTALL и задай отдельный пароль от 20 символов. Пароль хранится открытым текстом в каталоге State с ограниченными правами. Не публикуй State, agent.json и owner.txt. Служба HyperPanel запускается автоматически. Новые данные размещаются в HyperPanelData на выбранном диске. Журнал службы находится в Program Files\HyperPanel\State\service.log.

Проверь `tailscale serve status`. Если корневой маршрут HTTPS свободен, выполни

```powershell
tailscale serve --bg http://127.0.0.1:5188
```

Не включай Funnel и не открывай порты панели в интернет. Введи выведенное установщиком DNS-имя в клиенте. Для браузера используй HTTPS, логин hyperpanel и пароль панели.


## Обзор за 10 секунд

![Демонстрация HyperPanel](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/tour.gif)

[Скачать видео · MP4](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/tour.mp4)　·　Запись интерфейса с демонстрационными данными.

<details>
<summary>Для разработчиков · сборка, тесты и выпуск версий</summary>


Архив выпуска уже содержит rtc/hp-rtc.exe. При сборке из Git на Windows с Go версии из rtc/go.mod выполни из корня

```powershell
Push-Location rtc
go build -trimpath -buildvcs=false -o hp-rtc.exe .
Pop-Location
node desktop-auth.test.mjs
node monitoring.test.mjs
node rtc-input.test.mjs
```

Для vm-cleanup.test.cjs нужны Playwright, Chromium и WebKit. Проверки браузера используют имитацию ответов. Полный цикл чистой установки на Windows для beta.1 ещё не подтверждён.

## Версии
Ветка develop предназначена для изменений, main — для выпусков. Для новой версии обнови номер и инструкции, прогони тесты, перенеси изменения в main и поставь тег вида v0.3.0-beta.1. Публикуй ZIP с контрольной суммой SHA-256 как GitHub Pre-release. Сообщения об ошибках принимаются через Issues без паролей, адресов и личных данных.


</details>

Бета доступна для скачивания, установки, использования и тестирования. Условия сторонних компонентов перечислены в THIRD-PARTY.txt.
