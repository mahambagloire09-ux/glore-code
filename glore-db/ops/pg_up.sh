#!/bin/bash
# Démarre PostgreSQL local de test s'il est arrêté (l'environnement peut l'arrêter entre deux commandes).
pg_isready -q -h /var/tmp/glore-pg -p 54329 && exit 0
pgrep -x postgres >/dev/null || rm -f /var/tmp/glore-pg/data/postmaster.pid
su postgres -c "/usr/lib/postgresql/16/bin/pg_ctl -D /var/tmp/glore-pg/data -l /var/tmp/glore-pg/log -o '-k /var/tmp/glore-pg -p 54329 -c listen_addresses=' -w start" >/dev/null 2>&1
pg_isready -q -h /var/tmp/glore-pg -p 54329 && echo "PG relancé" || { echo "PG impossible à démarrer"; exit 1; }
