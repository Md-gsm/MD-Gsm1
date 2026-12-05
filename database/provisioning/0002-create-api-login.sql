-- The placeholder is replaced at install time and written only to a protected temporary SQL file.
CREATE ROLE mdgsm_api_runtime LOGIN PASSWORD __MDGSM_API_PASSWORD_SQL_LITERAL__ NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
GRANT mdgsm_runtime TO mdgsm_api_runtime WITH INHERIT TRUE, SET FALSE, ADMIN FALSE;
