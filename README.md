![HyperPanel Server](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/server-hero.png)

<p align="center"><a href="https://github.com/ArtyomMedved/HyperPanel">Все компоненты</a>　 /　 <a href="https://artyommedved.github.io/HyperPanel/">Инструкция</a>　 /　 <a href="https://artyommedved.github.io/HyperPanel/#trust">Проверить файл</a>　 /　 <a href="https://github.com/ArtyomMedved/HyperPanel-Server/releases">Релизы</a></p>

## На компьютере, где работают ВМ

Поставьте сервер на **Windows 11 Pro x64** с поддержкой Hyper-V. Для управления с другого компьютера скачайте [HyperPanel Client](https://github.com/ArtyomMedved/HyperPanel-Client). Если сервер уже настроен, этот шаг можно пропустить.

<a href="https://github.com/ArtyomMedved/HyperPanel-Server/releases/download/v0.3.0-beta.2/HyperPanel-Server-0.3.0-beta.2-Setup.exe"><img width="54%" src="https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/host-exe.png" alt="Установить сервер Windows"></a>

[Версия 0.3.0-beta.2](https://github.com/ArtyomMedved/HyperPanel-Server/releases/tag/v0.3.0-beta.2)　·　[SHA-256](https://github.com/ArtyomMedved/HyperPanel-Server/releases/download/v0.3.0-beta.2/HyperPanel-Server-0.3.0-beta.2-Setup.exe.sha256)　·　[Исходный код мастера](installer/)

> Для чистой установки на тестовом ПК. EXE без подписи издателя. Сохраните резервную копию. На Windows проверены распаковка и открытие формы. Полная установка пока не подтверждена.

## Четыре шага в мастере

![Настройка пароля, диска и доступа к рабочему столу в HyperPanel Server](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/setup-guide.gif)

[Открыть исходное окно](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/setup-01.png)　·　[Посмотреть пример заполнения](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/setup-02.png)

На снимках показан мастер Windows с демонстрационными данными. Упоминание Mac в версии β 2 относится и к клиенту Windows.

1. **Пароль.** Придумайте отдельный пароль от 20 символов и повторите его.
2. **Хранилище.** Выберите локальный диск NTFS. Для новых данных мастер создаст папку `HyperPanelData`.
3. **Рабочий стол.** Оставьте флажок снятым, если нужен только доступ к виртуальным машинам.
4. **Установка.** Подтвердите права администратора при запуске. Нажмите «Установить». После запроса на перезагрузку снова откройте мастер.

Войдите в Tailscale и подтвердите Serve, если появится запрос. В конце мастер покажет адрес. Скопируйте его в [клиент на Windows или Mac](https://github.com/ArtyomMedved/HyperPanel-Client).

## Что изменится на ПК

| Компонент | Назначение |
| --- | --- |
| Hyper-V | Запускает виртуальные машины. Мастер может включить этот компонент Windows. |
| Node.js, PowerShell 7 и Tailscale | Мастер скачивает отсутствующие пакеты и проверяет SHA-256. Уже установленные версии сохраняет. |
| Служба HyperPanel | Стартует вместе с Windows и получает права управления всеми ВМ. |
| Tailscale Serve | Предоставляет владельцу доступ по HTTPS внутри сети. При конфликте с существующим маршрутом мастер остановится. |
| Агент рабочего стола | По выбору запускается при входе пользователя и даёт управление сеансом Windows. |

Пароль хранится в открытом виде в каталоге State с ограниченными правами. FFmpeg в комплект не входит. Автоматического отката нет.

[Если установка остановилась](https://artyommedved.github.io/HyperPanel/#faq)　·　[Сообщить об ошибке](https://github.com/ArtyomMedved/HyperPanel-Server/issues/new)

<details>
<summary>Если мастер остановился · сборки из develop</summary>

Эти подсказки относятся к ветке `develop`. В опубликованной β 2 названия кнопок и порядок проверок могут отличаться.

| Что вы видите | Что делать |
| --- | --- |
| «Включить Hyper-V» | При новой установке мастер сначала проверяет компонент Windows. Нажмите кнопку, дождитесь завершения, перезагрузите Windows вручную и снова откройте мастер. Автоматической перезагрузки нет. |
| Изменение Hyper-V ожидает перезагрузки | Закройте мастер и перезагрузите Windows. Повторно включать компонент не нужно. Поля пароля появятся после подтверждения готовности Hyper-V. |
| Не удалось проверить Hyper-V | Убедитесь, что ваша редакция Windows поддерживает Hyper-V. Нажмите «Проверить снова». Проверка сама по себе не включает компонент. |
| Мастер просит обновить PowerShell или Node.js | Проверьте уже установленные версии. Нужны PowerShell от 7.4 и Node.js от 24 с модулем SQLite. Обновите указанный компонент и снова откройте мастер. |
| На выбранном диске уже есть `HyperPanelData` | Для новой установки выберите другой локальный диск NTFS. Сохраните существующую папку с данными. |
| Папка сервера уже существует | Проверьте службу HyperPanel в приложении «Службы». Установка поверх готового сервера пока не поддерживается. Не удаляйте папку вручную. |
| Кнопка «Завершить подключение», поля скрыты | Пароль уже сохранён. Проверьте вход в исходную сеть Tailscale, MagicDNS и HTTPS. Нажмите «Завершить подключение». Если окно оставалось открытым после ошибки, нажмите «Повторить». |
| Tailscale Serve занят другим приложением | Мастер остановился, чтобы сохранить действующий маршрут. Уточните, какое приложение его использует, прежде чем менять настройки. |
| Не удалось загрузить MSI | Проверьте подключение и доступ к сайту указанного пакета. Для ошибки TLS проверьте дату, время, обновления Windows и прокси. Повторите попытку без отключения проверки сертификатов. |
| Не совпала SHA-256 | Установка пакета остановлена. Повторите загрузку из доверенной сети. Если ошибка повторяется, сообщите название пакета и этап без личных данных. |

После подключения скопируйте адрес сервера в клиент. Для входа используйте пароль HyperPanel, который задали в начале установки.

</details>

## Пределы ресурсов ВМ

В мастере и настройках доступны ползунок и точное числовое поле.
Ввод выше верхней границы ограничивается с пояснением. Перед сохранением
проверяются целые значения и порядок минимума, стартовой и максимальной памяти.

- vCPU ограничены числом логических процессоров, видимых рабочему процессу,
  и поколением ВМ (до 64 для первого поколения).
- Память ограничена общим объёмом, видимым Windows. Лимит панели на стартовую
  память составляет 8192 МиБ при создании и 32768 МиБ при редактировании.
  Запуск зависит также от текущей нагрузки и резерва хоста.
- Для нового VHDX учитывается свободное место целевого тома. При увеличении
  существующего учитывается и занятая часть файла. Верхняя граница панели
  составляет 2048 ГиБ. Место не резервируется, динамический VHDX растёт при записи.

Сервер повторяет проверки перед изменением. Если данные недоступны, обнови
страницу и проверь доступность тома и служб Windows. Для проверки без Hyper-V
запусти `pwsh -File tests/resource-limits.ps1` и `node resource-limits.test.cjs`
с установленными Playwright, Chromium и WebKit.

<details>
<summary>Сборка EXE и тестирование</summary>

Для сборки нужны Python 3.10+, Git и Go версии из `rtc/go.mod`. На macOS установите Mono с Roslyn (`csc`) и профилем .NET Framework 4.7.1. На Windows x64 нужны Visual Studio Build Tools с MSBuild, Roslyn и .NET Framework 4.8. Вместо `python3` можно использовать `py -3`. Для тестов установите Node.js 24 или новее с SQLite. Выполните в корне репозитория

```sh
python3 installer/build.py
node desktop-auth.test.mjs
node monitoring.test.mjs
node rtc-input.test.mjs
```

Сборка создаёт Windows x64 EXE со встроенным архивом сервера и файл SHA-256 в dist. В Windows CI две последовательные сборки одного коммита должны совпасть при одинаковом окружении. Между разными версиями компилятора, Go и библиотек сжатия хеши могут различаться. Артефакт проверки доступен пять дней. Перед запуском сверьте хеш EXE с итогом соответствующего запуска Actions. Параметр `--check` проверяет распаковку во временной папке без установки.

Для **новой сборки из этой ветки** доступна отдельная проверка загрузки. В опубликованной β 2 этого режима нет. Из каталога `dist` на Windows запустите в PowerShell

```powershell
$check = Start-Process .\HyperPanel-Server-0.3.0-beta.2-Setup.exe -ArgumentList '--check-downloads' -Wait -PassThru -RedirectStandardOutput downloads.txt -RedirectStandardError errors.txt
Get-Content downloads.txt, errors.txt
$check.ExitCode
```

Процесс мастера выводит целевую платформу и настройку TLS, скачивает официальные MSI PowerShell, Node.js и Tailscale во временную папку и сверяет SHA-256. Код 0 означает успех. Проверка не запрашивает повышение прав, не запускает MSI и не меняет политики Windows. Тесты ошибок в `DownloadTests.cs` работают без сети.

Для проверок интерфейса нужны Playwright, Chromium и WebKit. Сценарии используют тестовые данные. Они не подключаются к Hyper-V и не удаляют виртуальные машины.

```sh
node host-monitor.test.cjs
node history-page.test.cjs
node vm-cleanup.test.cjs
```

</details>

Бета доступна для скачивания, установки, использования и тестирования. [Сторонние компоненты](THIRD-PARTY.txt)

<p align="center"><a href="https://github.com/ArtyomMedved/HyperPanel-Server/commits/main"><img alt="Последний коммит" src="https://img.shields.io/github/last-commit/ArtyomMedved/HyperPanel-Server?style=flat-square&color=75e5ce&label=commit"></a> <a href="https://github.com/ArtyomMedved/HyperPanel-Server/stargazers"><img alt="Звёзды GitHub" src="https://img.shields.io/github/stars/ArtyomMedved/HyperPanel-Server?style=flat-square&color=ffd08b&label=stars"></a> <a href="https://github.com/ArtyomMedved/HyperPanel-Server/issues"><img alt="Открытые вопросы" src="https://img.shields.io/github/issues/ArtyomMedved/HyperPanel-Server?style=flat-square&color=8ab8fc&label=issues"></a></p>

### Управление экраном

На странице консоли и рабочего стола кнопка ввода находится рядом с названием.
На хосте по умолчанию действует просмотр. Для управления нажми «Управлять сервером».
«Клавиши» открывают специальные сочетания, «Параметры» — видео, качество,
показатели соединения и переподключение. Shift+Esc возвращает ввод браузеру.
Для проверки с локальными кадрами нужен Playwright с Chromium и WebKit
и команда `node console-ui.test.cjs`.
