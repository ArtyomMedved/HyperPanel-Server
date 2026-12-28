![HyperPanel Server · Windows](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/setup.png)

<p align="center"><a href="https://artyommedved.github.io/HyperPanel/"><b>Документация</b></a>　·　<a href="https://artyommedved.github.io/HyperPanel/#trust">Проверить файл</a>　·　<a href="https://artyommedved.github.io/HyperPanel/#faq">Помощь</a>　·　<a href="https://artyommedved.github.io/HyperPanel/#activity">История звёзд ↗</a></p>

<p align="center"><a href="https://github.com/ArtyomMedved/HyperPanel-Server/commits/main"><img alt="Последний коммит" src="https://img.shields.io/github/last-commit/ArtyomMedved/HyperPanel-Server?style=flat-square&color=75e5ce&label=commit"></a> <a href="https://github.com/ArtyomMedved/HyperPanel-Server/stargazers"><img alt="Звёзды GitHub" src="https://img.shields.io/github/stars/ArtyomMedved/HyperPanel-Server?style=flat-square&color=ffd08b&label=stars"></a> <a href="https://github.com/ArtyomMedved/HyperPanel-Server/issues"><img alt="Открытые вопросы" src="https://img.shields.io/github/issues/ArtyomMedved/HyperPanel-Server?style=flat-square&color=8ab8fc&label=issues"></a></p>

[← HyperPanel](https://github.com/ArtyomMedved/HyperPanel)　 /　 [Клиент для Mac →](https://github.com/ArtyomMedved/HyperPanel-Client)

Установите сервер на ПК с Windows 11 Pro x64. Он запускает виртуальные машины Hyper-V и передаёт управление в приложение на Mac через Tailscale.

<a href="https://github.com/ArtyomMedved/HyperPanel-Server/releases/download/v0.3.0-beta.2/HyperPanel-Server-0.3.0-beta.2-Setup.exe"><img width="55%" src="https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/download-win.png" alt="Скачать сервер Windows"></a>

**0.3.0-beta.2**　[SHA-256](https://github.com/ArtyomMedved/HyperPanel-Server/releases/download/v0.3.0-beta.2/HyperPanel-Server-0.3.0-beta.2-Setup.exe.sha256) · [Релизы](https://github.com/ArtyomMedved/HyperPanel-Server/releases) · [Код мастера](installer/)

> Только для чистой установки на тестовом ПК. EXE пока без подписи издателя. На Windows проверены распаковка, скрипты, создание окна и формат данных Tailscale. Полный цикл установки на чистой системе ещё не проверен.

## Установка без команд

1. Сохраните резервную копию. [Сверьте скачанный EXE](https://artyommedved.github.io/HyperPanel/#trust) и откройте его с правами администратора.
2. Задайте отдельный пароль от 20 символов и выберите диск NTFS. Новые данные попадут в папку `HyperPanelData`. Управление рабочим столом включайте по желанию.
3. Нажмите **Установить**. Мастер проверит Hyper-V и скачает недостающие PowerShell 7, Node.js и Tailscale. После запроса на перезагрузку снова откройте мастер.
4. Войдите в Tailscale через область уведомлений. Подтвердите Serve, если потребуется. Скопируйте адрес сервера в [клиент Mac](https://github.com/ArtyomMedved/HyperPanel-Client).

![Нагрузка хоста в интерфейсе HyperPanel на демоданных](https://raw.githubusercontent.com/ArtyomMedved/HyperPanel/main/media/host.png)

## Что меняется в Windows

Служба HyperPanel получает права администраторов Hyper-V на все ВМ хоста. Пароль хранится открытым текстом в каталоге State с ограниченными правами. При включении рабочего стола создаётся задача входа для текущего пользователя. FFmpeg для аппаратного видео в мастер не входит. Мастер сохраняет ранее установленные зависимости и останавливается при конфликте настроек Serve. Автоматического отката нет.

[Требования и решение проблем](https://artyommedved.github.io/HyperPanel/#faq) · [Сообщить об ошибке](https://github.com/ArtyomMedved/HyperPanel-Server/issues/new)

<details>
<summary>Сборка EXE и тестирование</summary>

На macOS с Mono, Python 3 и Go версии из rtc/go.mod выполните в корне репозитория

```sh
python3 installer/build.py
node desktop-auth.test.mjs
node monitoring.test.mjs
node rtc-input.test.mjs
```

Сборка создаёт Windows x64 EXE и SHA-256 в dist. Параметр `--check` проверяет распаковку во временной папке без установки. Для теста vm-cleanup.test.cjs нужны Playwright, Chromium и WebKit.

</details>

Бета доступна для скачивания, установки, использования и тестирования. [Сторонние компоненты](THIRD-PARTY.txt)
