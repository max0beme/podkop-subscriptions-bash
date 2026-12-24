Предупрежение! Эта хрень на 100% написана через Claude Sonnet и я не беру на себя ответственность, если ваш роутер случайно взорвётся/сломается/будет переписан на Rust и начнёт работать в 6,9 раз быстрее и т.д.

# Podkop Subscriptions (sh)

Порт [procudin/podkop-subscriptions](https://github.com/procudin/podkop-subscriptions) с Python на POSIX sh (ash). Python не нужен: достаточно busybox, `curl` и `coreutils-base64`, которые уже есть на роутере с podkop.

Регулярные выражения в фильтре — в формате `grep -E` (без `\d`, `(?i)` и lookahead).

## Формат конфигурации

```txt
# Файл конфигурации подписок для Podkop
# Состоит из 6 колонок (и необязательной 7-й), с разделителем ::
# Поля:
# 1: Название секции в /etc/config/podkop (нечувствительно к регистру).
# 2: Ссылка на подписку.
# 3: Фильтр в виде регулярного выражения. Позволяет отфильтровать только нужные ссылки-подключения. Если нужны все — оставить пустым.
# 4: Режим фильтрации (ifmatch - оставить все совпавшие с регуляркой ссылки, ifnotmatch - все несовпавшие).
# 5: Тип подключения в podkop (urltest или selector).
# 6: Поведение, если после фильтрации ссылок не найдено (all - добавить все без фильтра, skip - пропустить секцию).
# 7: Необязательно: регулярное выражение для исключения. Применяется вместе с фильтром из колонки 3.
#    Пример "оставить germany, убрать premium":
#    FOREIGN3 :: http://example.org/ :: germany :: ifmatch :: urltest :: skip :: premium

RUSSIA   :: http://example.org/ :: russia                :: ifmatch    :: urltest :: all
FOREIGN1 :: http://example.org/ :: russia                :: ifnotmatch :: urltest :: all
FOREIGN2 :: http://example.org/ :: latvia|germany|sweden :: ifmatch    :: urltest :: all
```

## Установка

С веб-интерфейсом LuCI (страница на английском: **Services → Podkop Subscriptions**):

```sh
wget -qO- https://raw.githubusercontent.com/max0beme/podkop-subscriptions-sh/main/install.sh | sh
```

Без LuCI:

```sh
wget -qO- https://raw.githubusercontent.com/max0beme/podkop-subscriptions-sh/main/install.sh | sh -s -- --no-luci
```

Повторный запуск обновляет программу. Файл `/etc/config/podkop-subs` не перезаписывается.

## Использование без LuCI

```sh
nano /etc/config/podkop-subs
cp /etc/config/podkop /etc/config/podkop-backup
/usr/bin/podkop-sub-updater.sh

# Откат при проблемах
cp -f /etc/config/podkop-backup /etc/config/podkop
/etc/init.d/podkop restart
```

## Запуск по расписанию (Cron)

Для автоматического обновления ссылок добавьте скрипт в системный планировщик задач (`crontab -e`).

```txt
# Обновление каждые 15 минут
*/15 * * * * /usr/bin/podkop-sub-updater.sh > /dev/null 2>&1
```

Оригинальная Python-версия (`podkop-sub-updater.py`) сохранена в репозитории.
