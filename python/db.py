"""
db.py
Shared database connection for every Python script in this project.

Connects to the local SQL Server with Windows Authentication (the same
login SSMS uses), so no password is stored anywhere.
"""

from sqlalchemy import create_engine

SERVER = "localhost"
DATABASE = "AdventureWorksDW2025"
DRIVER = "ODBC Driver 18 for SQL Server"


def get_engine():
    """Return a SQLAlchemy engine for the project database.

    trusted_connection=yes       -> Windows Authentication
    TrustServerCertificate=yes   -> same as ticking "Trust server
                                    certificate" in SSMS (local server
                                    uses a self-signed certificate)
    fast_executemany=True        -> fast bulk inserts when Python writes
                                    the forecast back to SQL
    """
    url = (
        f"mssql+pyodbc://@{SERVER}/{DATABASE}"
        f"?driver={DRIVER.replace(' ', '+')}"
        "&trusted_connection=yes"
        "&TrustServerCertificate=yes"
    )
    return create_engine(url, fast_executemany=True)
