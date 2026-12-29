-- Idempotent. Creates the database and a least-privilege login for the running API.
-- Migrations use the admin login; the API itself can only read and write rows.
IF DB_ID('PowerOps') IS NULL CREATE DATABASE PowerOps;
GO
IF SUSER_ID('powerops_app') IS NULL
  CREATE LOGIN powerops_app WITH PASSWORD = '$(APP_PASSWORD)', CHECK_POLICY = ON;
ELSE
  ALTER LOGIN powerops_app WITH PASSWORD = '$(APP_PASSWORD)';
GO
USE PowerOps;
GO
IF USER_ID('powerops_app') IS NULL CREATE USER powerops_app FOR LOGIN powerops_app;
ALTER ROLE db_datareader ADD MEMBER powerops_app;
ALTER ROLE db_datawriter ADD MEMBER powerops_app;
GO
