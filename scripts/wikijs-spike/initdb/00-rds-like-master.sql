-- Like RDS: the master user is not a superuser; it has CREATEROLE and CREATEDB and owns
-- the initial database (RDS creates `wiki` from db_name, owned by the master).
CREATE ROLE rdsmaster WITH LOGIN CREATEROLE CREATEDB PASSWORD 'spike-master-password';
CREATE DATABASE wiki OWNER rdsmaster;
