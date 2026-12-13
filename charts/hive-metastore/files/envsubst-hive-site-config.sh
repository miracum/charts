#!/bin/bash

set -euxo pipefail

echo "Generating Hive configuration from template"

envsubst </hive-site.tmpl.xml >/opt/hive/conf/hive-site.xml

# PostgreSQL 19 removed non-standard string literals and rejects `SET standard_conforming_strings = off` and
# `SET escape_string_warning = off`, which Hive's schema init scripts still contain as pg_dump leftovers.
# The scripts contain no backslash escapes, so removing both statements does not change their meaning.
echo "Removing settings unsupported by PostgreSQL 19 from Hive's Postgres schema init scripts"
sed -i -E '/^SET (standard_conforming_strings|escape_string_warning) = off;$/d' \
  "${HIVE_HOME}"/scripts/metastore/upgrade/postgres/hive-schema-*.postgres.sql

exec /entrypoint.sh
