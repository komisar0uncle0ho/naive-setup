# naive-setup
NaiveProxy automatic installer and management tool
# Naive Setup v1.1.2

Автоматический установщик NaiveProxy для Ubuntu 22.04 / 24.04 (AMD64).

## Установка

```bash
curl -fsSL https://raw.githubusercontent.com/komisar0uncle0ho/naive-setup/main/naive-setup-v1.1.2.sh -o /root/naive-setup.sh && bash /root/naive-setup.sh install example.com 10
```

Замените example.com на свой домен, а 10 — на необходимое количество пользователей.

## Управление

| Команда | Назначение |
|---|---|
| `naivectl status` | Статус сервера |
| `naivectl users list` | Ссылки пользователей |
| `naivectl users add 10` | Добавление клиентов |
| `naivectl check` | Проверка обновлений |
| `naivectl update` | Обновление сервера |
| `naivectl rollback` | Откат обновления |
| `naivectl test all` | Проверка клиентов |

## Возможности

- Загрузка официальных сборок.
- Автоматическое получение TLS-сертификатов.
- До 500 пользователей.
- Проверка SHA-256.
- Обновление с сохранением конфигурации.

Экспериментальная версия. Долговременная стабильность пока не подтверждена.
