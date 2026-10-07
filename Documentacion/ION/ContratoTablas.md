# Contrato de tablas compartidas con ION

Fecha de documentación: 2026-10-05.

Este documento conserva el DDL facilitado por el usuario para las tablas compartidas entre EBAY V2 e ION. Es material de referencia del [diseño de integración](IntegracionION.md), no un script de despliegue nuevo. No se ha ejecutado ni contrastado contra una base de datos.

## Dirección del intercambio

| Tabla | Uso confirmado |
| --- | --- |
| `dbo.COR_OUTBOX_ENTRY` | Solicitudes publicadas por EBAY V2 para ION; ION borra las entradas |
| `dbo.COR_OUTBOX_HEADERS` | Cabeceras de las solicitudes, relacionadas mediante `C_OUTBOX_ID` |
| `dbo.COR_INBOX_ENTRY` | Respuestas depositadas por ION para EBAY V2 |
| `dbo.COR_INBOX_HEADERS` | Cabeceras de las respuestas, relacionadas mediante `C_INBOX_ID` |

## Observaciones del DDL

1. Ambas tablas de entradas tienen la misma estructura. Su `C_ID` es `bigint IDENTITY(0,1)` y clave primaria clustered. El diseño debe admitir `0` como identificador válido.
2. `C_XML` es `varbinary(max) NOT NULL`.
3. `C_TENANT_ID` es obligatorio y `C_LOGICAL_ID` admite `NULL`.
4. `C_MESSAGE_PRIORITY` tiene default `4` y `C_WAS_PROCESSED` tiene default `0`. El DDL no determina su semántica completa.
5. `C_CREATED_DATE_TIME` es `datetime NOT NULL`, sin default ni información de zona horaria.
6. Las tablas de cabeceras tienen su propia identidad y una FK a la entrada, con `ON DELETE CASCADE`.
7. No se muestran índices sobre `C_INBOX_ID` o `C_OUTBOX_ID` distintos de las PK sobre `C_ID`. Se propone evaluar índices para esas búsquedas, tras confirmar los índices reales y las recomendaciones del conector.
8. No aparecen restricciones de unicidad sobre las claves de cabecera; el contrato recibido no garantiza una única fila por clave y mensaje.
9. No se han facilitado triggers existentes. Su ausencia en este DDL no demuestra que no existan en el entorno real.

## DDL de COR_INBOX_ENTRY

```sql
SET ANSI_NULLS ON
GO

SET QUOTED_IDENTIFIER ON
GO

CREATE TABLE [dbo].[COR_INBOX_ENTRY](
	[C_ID] [bigint] IDENTITY(0,1) NOT NULL,
	[C_XML] [varbinary](max) NOT NULL,
	[C_TENANT_ID] [nvarchar](250) NOT NULL,
	[C_MESSAGE_PRIORITY] [int] NOT NULL,
	[C_CREATED_DATE_TIME] [datetime] NOT NULL,
	[C_WAS_PROCESSED] [int] NOT NULL,
	[C_LOGICAL_ID] [nvarchar](250) NULL,
PRIMARY KEY CLUSTERED
(
	[C_ID] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO

ALTER TABLE [dbo].[COR_INBOX_ENTRY] ADD  DEFAULT ((4)) FOR [C_MESSAGE_PRIORITY]
GO

ALTER TABLE [dbo].[COR_INBOX_ENTRY] ADD  DEFAULT ((0)) FOR [C_WAS_PROCESSED]
GO
```

## DDL de COR_INBOX_HEADERS

```sql
SET ANSI_NULLS ON
GO

SET QUOTED_IDENTIFIER ON
GO

CREATE TABLE [dbo].[COR_INBOX_HEADERS](
	[C_ID] [bigint] IDENTITY(0,1) NOT NULL,
	[C_INBOX_ID] [bigint] NOT NULL,
	[C_HEADER_KEY] [nvarchar](250) NOT NULL,
	[C_HEADER_VALUE] [nvarchar](250) NOT NULL,
PRIMARY KEY CLUSTERED
(
	[C_ID] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO

ALTER TABLE [dbo].[COR_INBOX_HEADERS]  WITH CHECK ADD  CONSTRAINT [FK_INBOX_HEADER_ENTRY] FOREIGN KEY([C_INBOX_ID])
REFERENCES [dbo].[COR_INBOX_ENTRY] ([C_ID])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[COR_INBOX_HEADERS] CHECK CONSTRAINT [FK_INBOX_HEADER_ENTRY]
GO
```

## DDL de COR_OUTBOX_ENTRY

```sql
SET ANSI_NULLS ON
GO

SET QUOTED_IDENTIFIER ON
GO

CREATE TABLE [dbo].[COR_OUTBOX_ENTRY](
	[C_ID] [bigint] IDENTITY(0,1) NOT NULL,
	[C_XML] [varbinary](max) NOT NULL,
	[C_TENANT_ID] [nvarchar](250) NOT NULL,
	[C_MESSAGE_PRIORITY] [int] NOT NULL,
	[C_CREATED_DATE_TIME] [datetime] NOT NULL,
	[C_WAS_PROCESSED] [int] NOT NULL,
	[C_LOGICAL_ID] [nvarchar](250) NULL,
PRIMARY KEY CLUSTERED
(
	[C_ID] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO

ALTER TABLE [dbo].[COR_OUTBOX_ENTRY] ADD  DEFAULT ((4)) FOR [C_MESSAGE_PRIORITY]
GO

ALTER TABLE [dbo].[COR_OUTBOX_ENTRY] ADD  DEFAULT ((0)) FOR [C_WAS_PROCESSED]
```

## DDL de COR_OUTBOX_HEADERS

```sql
SET ANSI_NULLS ON
GO

SET QUOTED_IDENTIFIER ON
GO

CREATE TABLE [dbo].[COR_OUTBOX_HEADERS](
	[C_ID] [bigint] IDENTITY(0,1) NOT NULL,
	[C_OUTBOX_ID] [bigint] NOT NULL,
	[C_HEADER_KEY] [nvarchar](250) NOT NULL,
	[C_HEADER_VALUE] [nvarchar](250) NOT NULL,
PRIMARY KEY CLUSTERED
(
	[C_ID] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO

ALTER TABLE [dbo].[COR_OUTBOX_HEADERS]  WITH CHECK ADD  CONSTRAINT [FK_OUTBOX_HEADER_ENTRY] FOREIGN KEY([C_OUTBOX_ID])
REFERENCES [dbo].[COR_OUTBOX_ENTRY] ([C_ID])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[COR_OUTBOX_HEADERS] CHECK CONSTRAINT [FK_OUTBOX_HEADER_ENTRY]
GO
```

