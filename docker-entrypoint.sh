#!/bin/ash
set -e

: "${DATABASE_URL:?DATABASE_URL is required}"

# libpq reads neither Ecto's scheme nor its query options.
db_url=$(printf '%s' "$DATABASE_URL" | sed -e 's|^ecto://|postgresql://|' -e 's|?.*$||')

echo "-- Waiting for database ..."
while ! pg_isready -d "$db_url" -t 1; do
    sleep 1s
done

echo "-- Running migrations ..."
bin/migrate

echo "-- Starting!"
exec bin/server
