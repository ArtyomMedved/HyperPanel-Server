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
| Мастер просит обновить PowerShell или Node.js | Проверьте уже установленные версии. Нужны PowerShell от 7.4 и Node.js от 24 с модулем SQLite. Обновите указанный компонент и снова откройте мастер. |
| На выбранном диске уже есть `HyperPanelData` | Для новой установки выберите другой локальный диск NTFS. Сохраните существующую папку с данными. |
| Папка сервера уже существует | Проверьте службу HyperPanel в приложении «Службы». Установка поверх готового сервера пока не поддерживается. Не удаляйте папку вручную. |
| Кнопка «Завершить подключение», поля недоступны | Пароль уже сохранён. Проверьте вход в исходную сеть Tailscale, MagicDNS и HTTPS. Нажмите «Завершить подключение». Если окно оставалось открытым после ошибки, нажмите «Повторить». |
| Tailscale Serve занят другим приложением | Мастер остановился, чтобы сохранить действующий маршрут. Уточните, какое приложение его использует, прежде чем менять настройки. |

После подключения скопируйте адрес сервера в клиент. Для входа используйте пароль HyperPanel, который задали в начале установки.

</details>

<details>
<summary>Сборка EXE и тестирование</summary>

Для сборки на macOS нужны Mono, Python 3 и Go версии из `rtc/go.mod`. Для тестов установите Node.js 24 или новее с SQLite. Выполните в корне репозитория

```sh
python3 installer/build.py
node desktop-auth.test.mjs
node monitoring.test.mjs
node rtc-input.test.mjs
```

Сборка создаёт Windows x64 EXE и SHA-256 в dist. Параметр `--check` проверяет распаковку во временной папке без установки.

Для проверок интерфейса нужны Playwright, Chromium и WebKit. Сценарии используют тестовые данные. Они не подключаются к Hyper-V и не удаляют виртуальные машины.

```sh
node host-monitor.test.cjs
node history-page.test.cjs
node vm-cleanup.test.cjs
```

</details>

Бета доступна для скачивания, установки, использования и тестирования. [Сторонние компоненты](THIRD-PARTY.txt)

<p align="center"><a href="https://github.com/ArtyomMedved/HyperPanel-Server/commits/main"><img alt="Последний коммит" src="https://img.shields.io/github/last-commit/ArtyomMedved/HyperPanel-Server?style=flat-square&color=75e5ce&label=commit"></a> <a href="https://github.com/ArtyomMedved/HyperPanel-Server/stargazers"><img alt="Звёзды GitHub" src="https://img.shields.io/github/stars/ArtyomMedved/HyperPanel-Server?style=flat-square&color=ffd08b&label=stars"></a> <a href="https://github.com/ArtyomMedved/HyperPanel-Server/issues"><img alt="Открытые вопросы" src="https://img.shields.io/github/issues/ArtyomMedved/HyperPanel-Server?style=flat-square&color=8ab8fc&label=issues"></a></p>

## Как изменить доступ к рабочему столу после установки

Эта функция есть в мастере из текущей ветки. В опубликованном установщике beta.2 её ещё нет. Поддерживается завершённая установка Server 0.3.0 beta.2 со штатными файлами службы и агента.

Войдите в Windows под своей учётной записью администратора и откройте новый мастер. Он покажет состояние агента. По умолчанию доступ выключен. Для включения нажмите **Включить рабочий стол** и подтвердите выбор. Владелец панели сможет видеть экран и управлять мышью и клавиатурой. Агент запустится сразу и при последующих входах этого пользователя.

**Отключить рабочий стол** прерывает доступ и отключает автозапуск. Задача планировщика и настройки сопряжения сохраняются для повторного включения. Мастер не меняет пароль панели, сеть, права доступа и данные ВМ.

Если служба остановлена, версия несовместима или обнаружена чужая задача, мастер заблокирует изменение. Проверьте учётную запись Windows, версию сервера и состояние службы, затем нажмите **Проверить снова**. При ошибке мастер попытается вернуть прежнее состояние. Если восстановление не удалось, обратитесь в поддержку без передачи файлов конфигурации и ключей.
