# SSH session logging for Octoshell clusters

Установка выполняется на узле доступа кластера (`Core::Cluster#host`) под root.

## Что ставится

- `/usr/octo/ssh-sessions-report` — wrapper, единственная команда в sudoers;
- `/usr/octo/private/ssh-sessions-report.py` — parser, `0700 root:root`;
- `/etc/rsyslog.d/60-ssh-sessions.conf`;
- `/etc/ssh/sshd_config.d/60-ssh-sessions.conf`;
- `/etc/logrotate.d/ssh-sessions`;
- `/etc/systemd/system/ssh-sessions-boot.service`;
- `/var/log/ssh-sessions/events.log` (`0600 root:root`);
- `/etc/sudoers.d/octo-ssh-sessions`;
- ограниченный SSH-ключ Octoshell в `~octo/.ssh/authorized_keys`.

Скрипт лежит в стандартном для `Synchronizer` месте `/usr/octo/...`; система вызывает его
как `sudo -n /usr/octo/ssh-sessions-report --json --changed-since <ISO8601>`.

## Установка

```bash
sudo ./install.sh --public-key /tmp/octo.pub
```

Публичный ключ берётся со страницы кластера в Octoshell
(`Core::Cluster#public_key`) или командой:

```bash
bin/rails runner 'print Core::Cluster.find_by(name_ru: "vm_algo").public_key' > /tmp/octo.pub
```

## Проверка

```bash
sudo /usr/octo/ssh-sessions-report --json --changed-since 2026-12-01T00:00:00+03:00
sudo -u octo cat /var/log/ssh-sessions/events.log        # Permission denied
sudo -u octo sudo -n /usr/octo/ssh-sessions-report --log /etc/shadow  # exit 64
sudo sshd -T | grep -Ei 'clientalive|loglevel|tcpkeepalive'
systemctl is-active rsyslog ssh
systemctl is-enabled ssh-sessions-boot.service
```

Wrapper также принимает необязательный `--scan-since <ISO8601>`; Octoshell передаёт его,
чтобы не перечитывать всю историю на каждом инкрементальном импорте.

Первый импорт кластера (`ssh_sessions_synced_at` пуст) выполняется вручную кнопкой
«Импортировать сейчас». Плановая cron-синхронизация обрабатывает только кластеры,
у которых уже есть успешная синхронизация.

## Ограничения

- Wrapper принимает только `--json --changed-since <ISO8601> [--scan-since <ISO8601>]`;
  parser не входит в sudoers, поэтому `--log /etc/shadow` через sudo недоступен.
- `octo` не получает root-прав: только одну команду через sudo и только чтение отчёта.
- `ClientAliveInterval`/`LogLevel VERBOSE` влияют на всех пользователей узла.
