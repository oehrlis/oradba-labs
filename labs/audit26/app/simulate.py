#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: simulate.py
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.03.28
# Revision...: v0.3.0 (TVD_HR keys read at runtime, 2026-12-01)
# Purpose....: Oracle Unified Audit Lab - DML/DDL Simulation Loop
# Notes......: Generates realistic mixed workload for audit testing.
#              Uses python-oracledb Thin Mode (no Instant Client required).
#
#  Configuration via environment variables:
#    DB_HOST           Oracle DB hostname (default: auditlab)
#    DB_PORT           Oracle listener port (default: 1521)
#    DB_SERVICE        Oracle service name / PDB (default: AUDITPDB1)
#    APP_USER          Oracle user (default: TVD_HR_APPUSER)
#    APP_PASSWORD      Oracle user password (required)
#    SIMULATE_SCHEMA   Schema mode: 'tvd_hr' or 'scott' (default: tvd_hr)
#    SIMULATE_INTERVAL Pause between iterations in seconds (default: 30)
#
#  Per iteration (tvd_hr mode):
#    - 3-5 SELECT queries on TVD_HR tables
#    - 1 INSERT into TVD_HR.EMPLOYEES (with cleanup via DELETE)
#    - 1 UPDATE on TVD_HR.EMPLOYEES
#    - 1 DELETE from TVD_HR.EMPLOYEES
#    - 1/10 probability: failed login attempt (wrong password)
#    - 1/20 probability: DDL attempt as app user (expected FAIL)
#
#  Per iteration (scott mode):
#    - 3-5 SELECT queries on SCOTT tables
#    - 1 INSERT into SCOTT.EMP (with cleanup via DELETE)
#    - 1 UPDATE on SCOTT.EMP
#    - 1 DELETE from SCOTT.EMP
#    - 1/10 probability: failed login attempt (wrong password)
#    - 1/20 probability: DDL attempt as app user (expected FAIL)
#
#  Graceful shutdown: SIGTERM / SIGINT handled
#
# Reference..: https://github.com/oehrlis/oradba-labs (labs/audit26/app, from ora-db-audit-eng lab/app)
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------

import os
import signal
import sys
import random
import time
import datetime
import socket

import oracledb

# Requires Python 3.10+ for union type syntax (int | None)
# Base image: python:3.12-alpine (see lab/app/Dockerfile)

# ------------------------------------------------------------------------------
# Configuration from environment
# ------------------------------------------------------------------------------
DB_HOST           = os.environ.get("DB_HOST",          "auditlab")
DB_PORT           = int(os.environ.get("DB_PORT",       "1521"))
DB_SERVICE        = os.environ.get("DB_SERVICE",        "AUDITPDB1")
APP_USER          = os.environ.get("APP_USER",          "TVD_HR_APPUSER")
APP_PASSWORD      = os.environ.get("APP_PASSWORD",      "")
SIMULATE_SCHEMA   = os.environ.get("SIMULATE_SCHEMA", "tvd_hr").lower()
SIMULATE_INTERVAL = int(os.environ.get("SIMULATE_INTERVAL", "30"))

# Container hostname (used in log output to distinguish replicas)
CONTAINER_HOST = socket.gethostname()

# Shutdown flag
_shutdown = False


# ------------------------------------------------------------------------------
# Signal handling - graceful shutdown on SIGTERM/SIGINT
# ------------------------------------------------------------------------------
def _handle_signal(signum, frame):
    global _shutdown
    log("INFO", f"Signal {signum} received - initiating graceful shutdown")
    _shutdown = True


signal.signal(signal.SIGTERM, _handle_signal)
signal.signal(signal.SIGINT,  _handle_signal)


# ------------------------------------------------------------------------------
# Logging
# ------------------------------------------------------------------------------
def log(level: str, message: str) -> None:
    ts = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    print(f"{ts} [{CONTAINER_HOST}] [{level:5s}] {message}", flush=True)


# ------------------------------------------------------------------------------
# Wait for DB to become available
# ------------------------------------------------------------------------------
def wait_for_db(max_retries: int = 60, delay: int = 10) -> oracledb.Connection:
    """Retry connection until DB is ready or max_retries exceeded."""
    dsn = oracledb.makedsn(DB_HOST, DB_PORT, service_name=DB_SERVICE)
    log("INFO", f"Connecting to {APP_USER}@{DB_HOST}:{DB_PORT}/{DB_SERVICE}")

    for attempt in range(1, max_retries + 1):
        if _shutdown:
            log("INFO", "Shutdown requested during startup - exiting")
            sys.exit(0)
        try:
            conn = oracledb.connect(
                user=APP_USER,
                password=APP_PASSWORD,
                dsn=dsn,
            )
            log("INFO", f"Connected successfully on attempt {attempt}")
            return conn
        except oracledb.DatabaseError as e:
            log("WARN", f"Attempt {attempt}/{max_retries} failed: {e} - retrying in {delay}s")
            time.sleep(delay)

    log("ERROR", "Could not connect after max retries - exiting")
    sys.exit(1)


# ------------------------------------------------------------------------------
# Simulation helpers
# ------------------------------------------------------------------------------

def run_selects_hr(conn: oracledb.Connection) -> int:
    """Execute 3-5 SELECT queries across TVD_HR tables. Returns count of ok."""
    queries = [
        ("TVD_HR.EMPLOYEES",    "SELECT employee_id, first_name, last_name, salary FROM TVD_HR.EMPLOYEES WHERE ROWNUM <= 5"),
        ("TVD_HR.DEPARTMENTS",  "SELECT department_id, department_name FROM TVD_HR.DEPARTMENTS ORDER BY department_id FETCH FIRST 5 ROWS ONLY"),
        ("TVD_HR.JOBS",         "SELECT job_id, job_title, min_salary, max_salary FROM TVD_HR.JOBS ORDER BY job_title FETCH FIRST 5 ROWS ONLY"),
        ("TVD_HR.JOB_HISTORY",  "SELECT employee_id, start_date, job_id FROM TVD_HR.JOB_HISTORY FETCH FIRST 5 ROWS ONLY"),
        ("TVD_HR.EMPLOYEES/AVG","SELECT department_id, ROUND(AVG(salary),2) AS avg_sal FROM TVD_HR.EMPLOYEES GROUP BY department_id ORDER BY 1 FETCH FIRST 5 ROWS ONLY"),
        ("TVD_HR.REGIONS",      "SELECT region_id, region_name FROM TVD_HR.REGIONS FETCH FIRST 5 ROWS ONLY"),
        ("TVD_HR.LOCATIONS",    "SELECT location_id, city, country_id FROM TVD_HR.LOCATIONS FETCH FIRST 5 ROWS ONLY"),
    ]
    count = random.randint(3, 5)
    selected = random.sample(queries, min(count, len(queries)))
    ok = 0
    with conn.cursor() as cur:
        for label, sql in selected:
            try:
                cur.execute(sql)
                rows = cur.fetchall()
                log("INFO", f"SELECT {label}: {len(rows)} rows")
                ok += 1
            except oracledb.DatabaseError as e:
                log("WARN", f"SELECT {label}: FAILED - {e}")
    return ok


def run_selects_scott(conn: oracledb.Connection) -> int:
    """Execute 3-5 SELECT queries on SCOTT schema tables. Returns count of ok."""
    queries = [
        ("SCOTT.EMP",       "SELECT empno, ename, job, sal, deptno FROM SCOTT.EMP WHERE ROWNUM <= 10"),
        ("SCOTT.DEPT",      "SELECT deptno, dname, loc FROM SCOTT.DEPT"),
        ("SCOTT.SALGRADE",  "SELECT grade, losal, hisal FROM SCOTT.SALGRADE"),
        ("SCOTT.EMP/AVG",   "SELECT deptno, ROUND(AVG(sal),2) AS avg_sal FROM SCOTT.EMP GROUP BY deptno ORDER BY 1"),
        ("SCOTT.EMP/TOP",   "SELECT ename, sal, job FROM SCOTT.EMP ORDER BY sal DESC FETCH FIRST 3 ROWS ONLY"),
    ]
    count = random.randint(3, 5)
    selected = random.sample(queries, min(count, len(queries)))
    ok = 0
    with conn.cursor() as cur:
        for label, sql in selected:
            try:
                cur.execute(sql)
                rows = cur.fetchall()
                log("INFO", f"SELECT {label}: {len(rows)} rows")
                ok += 1
            except oracledb.DatabaseError as e:
                log("WARN", f"SELECT {label}: FAILED - {e}")
    return ok


_HR_KEYS: tuple[list[str], list[int]] | None = None


def hr_reference_keys(conn: oracledb.Connection) -> tuple[list[str], list[int]]:
    """Valid JOB_ID and DEPARTMENT_ID values, read once from TVD_HR (the data differs between TVD_HR versions)."""
    global _HR_KEYS
    if _HR_KEYS is None:
        with conn.cursor() as cur:
            cur.execute("SELECT job_id FROM tvd_hr.jobs")
            jobs = [r[0] for r in cur.fetchall()]
            cur.execute("SELECT department_id FROM tvd_hr.departments")
            depts = [r[0] for r in cur.fetchall()]
        if not jobs or not depts:
            raise oracledb.DatabaseError("TVD_HR.JOBS or TVD_HR.DEPARTMENTS is empty")
        _HR_KEYS = (jobs, depts)
    return _HR_KEYS


def run_insert_hr(conn: oracledb.Connection) -> int | None:
    """Insert one employee into TVD_HR.EMPLOYEES. Returns new employee_id or None."""
    # Generate a plausible employee ID (high range to avoid PK conflicts)
    new_id = random.randint(90000, 99999)
    first_names = ["Test", "Sim", "Lab", "Audit", "Mock"]
    last_names  = ["User", "Tester", "Simbot", "Auditor", "Runner"]
    jobs, dept_ids = hr_reference_keys(conn)

    fn = random.choice(first_names)
    ln = random.choice(last_names)
    job = random.choice(jobs)
    dept = random.choice(dept_ids)
    email = f"SIM{new_id}"
    salary = round(random.uniform(3000, 12000), 2)

    sql = """
        INSERT INTO TVD_HR.EMPLOYEES
            (employee_id, first_name, last_name, email,
             hire_date, job_id, salary, department_id)
        VALUES
            (:eid, :fn, :ln, :email, SYSDATE, :job, :sal, :dept)
    """
    try:
        with conn.cursor() as cur:
            cur.execute(sql, eid=new_id, fn=fn, ln=ln, email=email,
                        job=job, sal=salary, dept=dept)
        conn.commit()
        log("INFO", f"INSERT TVD_HR.EMPLOYEES employee_id={new_id}: OK")
        return new_id
    except oracledb.DatabaseError as e:
        conn.rollback()
        log("WARN", f"INSERT TVD_HR.EMPLOYEES: FAILED - {e}")
        return None


def run_insert_scott(conn: oracledb.Connection) -> int | None:
    """Insert one employee into SCOTT.EMP. Returns new empno or None."""
    new_empno = random.randint(9000, 9999)
    names  = ["SIMBOT", "TESTER", "AUDITOR", "LABUSER", "RUNNER"]
    jobs   = ["CLERK", "ANALYST", "SALESMAN", "MANAGER"]
    depts  = [10, 20, 30, 40]
    ename  = random.choice(names)
    job    = random.choice(jobs)
    deptno = random.choice(depts)
    sal    = round(random.uniform(800, 4000), 2)
    sql = """
        INSERT INTO SCOTT.EMP (empno, ename, job, hiredate, sal, deptno)
        VALUES (:empno, :ename, :job, SYSDATE, :sal, :deptno)
    """
    try:
        with conn.cursor() as cur:
            cur.execute(sql, empno=new_empno, ename=ename, job=job,
                        sal=sal, deptno=deptno)
        conn.commit()
        log("INFO", f"INSERT SCOTT.EMP empno={new_empno}: OK")
        return new_empno
    except oracledb.DatabaseError as e:
        conn.rollback()
        log("WARN", f"INSERT SCOTT.EMP: FAILED - {e}")
        return None


def run_update_hr(conn: oracledb.Connection, inserted_id: int | None) -> None:
    """Update salary of an employee. Prefers self-inserted record."""
    if inserted_id is not None:
        employee_id = inserted_id
    else:
        # Pick a random existing employee
        with conn.cursor() as cur:
            cur.execute(
                "SELECT employee_id FROM TVD_HR.EMPLOYEES "
                "WHERE employee_id NOT IN (100) ORDER BY DBMS_RANDOM.VALUE FETCH FIRST 1 ROWS ONLY"
            )
            row = cur.fetchone()
            employee_id = row[0] if row else None

    if employee_id is None:
        log("WARN", "UPDATE TVD_HR.EMPLOYEES: no target found - skip")
        return

    new_salary = round(random.uniform(3000, 15000), 2)
    try:
        with conn.cursor() as cur:
            cur.execute(
                "UPDATE TVD_HR.EMPLOYEES SET salary = :sal "
                "WHERE employee_id = :eid",
                sal=new_salary, eid=employee_id
            )
        conn.commit()
        log("INFO", f"UPDATE TVD_HR.EMPLOYEES employee_id={employee_id} salary={new_salary}: OK")
    except oracledb.DatabaseError as e:
        conn.rollback()
        log("WARN", f"UPDATE TVD_HR.EMPLOYEES employee_id={employee_id}: FAILED - {e}")


def run_update_scott(conn: oracledb.Connection, inserted_empno: int | None) -> None:
    """Update salary of an employee in SCOTT.EMP. Prefers self-inserted record."""
    if inserted_empno is not None:
        empno = inserted_empno
    else:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT empno FROM SCOTT.EMP ORDER BY DBMS_RANDOM.VALUE FETCH FIRST 1 ROWS ONLY"
            )
            row = cur.fetchone()
            empno = row[0] if row else None

    if empno is None:
        log("WARN", "UPDATE SCOTT.EMP: no target found - skip")
        return

    new_sal = round(random.uniform(800, 5000), 2)
    try:
        with conn.cursor() as cur:
            cur.execute(
                "UPDATE SCOTT.EMP SET sal = :sal WHERE empno = :empno",
                sal=new_sal, empno=empno
            )
        conn.commit()
        log("INFO", f"UPDATE SCOTT.EMP empno={empno} sal={new_sal}: OK")
    except oracledb.DatabaseError as e:
        conn.rollback()
        log("WARN", f"UPDATE SCOTT.EMP empno={empno}: FAILED - {e}")


def run_delete_hr(conn: oracledb.Connection, inserted_id: int | None) -> None:
    """Delete an employee. Prefers self-inserted record."""
    if inserted_id is not None:
        employee_id = inserted_id
    else:
        # Pick a random high-range employee (avoid deleting core data)
        with conn.cursor() as cur:
            cur.execute(
                "SELECT employee_id FROM TVD_HR.EMPLOYEES "
                "WHERE employee_id >= 90000 ORDER BY DBMS_RANDOM.VALUE FETCH FIRST 1 ROWS ONLY"
            )
            row = cur.fetchone()
            employee_id = row[0] if row else None

    if employee_id is None:
        log("INFO", "DELETE TVD_HR.EMPLOYEES: no simulation record to delete - skip")
        return

    try:
        with conn.cursor() as cur:
            cur.execute(
                "DELETE FROM TVD_HR.EMPLOYEES WHERE employee_id = :eid",
                eid=employee_id
            )
        conn.commit()
        log("INFO", f"DELETE TVD_HR.EMPLOYEES employee_id={employee_id}: OK")
    except oracledb.DatabaseError as e:
        conn.rollback()
        log("WARN", f"DELETE TVD_HR.EMPLOYEES employee_id={employee_id}: FAILED - {e}")


def run_delete_scott(conn: oracledb.Connection, inserted_empno: int | None) -> None:
    """Delete an employee from SCOTT.EMP. Prefers self-inserted record."""
    if inserted_empno is not None:
        empno = inserted_empno
    else:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT empno FROM SCOTT.EMP WHERE empno >= 9000 "
                "ORDER BY DBMS_RANDOM.VALUE FETCH FIRST 1 ROWS ONLY"
            )
            row = cur.fetchone()
            empno = row[0] if row else None

    if empno is None:
        log("INFO", "DELETE SCOTT.EMP: no simulation record to delete - skip")
        return

    try:
        with conn.cursor() as cur:
            cur.execute("DELETE FROM SCOTT.EMP WHERE empno = :empno", empno=empno)
        conn.commit()
        log("INFO", f"DELETE SCOTT.EMP empno={empno}: OK")
    except oracledb.DatabaseError as e:
        conn.rollback()
        log("WARN", f"DELETE SCOTT.EMP empno={empno}: FAILED - {e}")


def run_failed_login() -> None:
    """Attempt login with wrong password - expected to fail (generates audit record)."""
    dsn = oracledb.makedsn(DB_HOST, DB_PORT, service_name=DB_SERVICE)
    wrong_pwd = "W" + APP_PASSWORD[::-1] + "!WRONG"
    try:
        oracledb.connect(user=APP_USER, password=wrong_pwd, dsn=dsn)
        log("WARN", "FAILED_LOGIN: Unexpectedly succeeded (password rotation?)")
    except oracledb.DatabaseError as e:
        err_code = e.args[0].code if e.args else 0
        log("INFO", f"FAILED_LOGIN {APP_USER}@{DB_SERVICE}: expected ORA-{err_code} (audit record generated)")


def run_ddl_attempt(conn: oracledb.Connection) -> None:
    """Attempt DDL as app user - expected to fail (app user has no DDL rights)."""
    if SIMULATE_SCHEMA == "scott":
        sql = "CREATE TABLE SCOTT.SIM_FORBIDDEN_TEST (id NUMBER PRIMARY KEY)"
        target = "SCOTT.SIM_FORBIDDEN_TEST"
    else:
        sql = "CREATE TABLE TVD_HR.SIM_FORBIDDEN_TEST (id NUMBER PRIMARY KEY)"
        target = "TVD_HR.SIM_FORBIDDEN_TEST"
    try:
        with conn.cursor() as cur:
            cur.execute(sql)
        # DDL auto-commits in Oracle - cannot rollback; table exists until manually dropped
        log("WARN", f"DDL_ATTEMPT: CREATE TABLE {target} unexpectedly succeeded - check role grants!")
    except oracledb.DatabaseError as e:
        err_code = e.args[0].code if e.args else 0
        log("INFO", f"DDL_ATTEMPT CREATE TABLE {target}: expected ORA-{err_code} (audit record generated)")


# ------------------------------------------------------------------------------
# Main simulation loop
# ------------------------------------------------------------------------------
def simulate_once(conn: oracledb.Connection, iteration: int) -> None:
    """Execute one full simulation iteration."""
    log("INFO", f"--- Iteration {iteration} [{SIMULATE_SCHEMA.upper()}] ---")

    if SIMULATE_SCHEMA == "tvd_hr":
        run_selects_hr(conn)
        inserted_id = run_insert_hr(conn)
        run_update_hr(conn, inserted_id)
        run_delete_hr(conn, inserted_id)
    else:
        run_selects_scott(conn)
        inserted_id = run_insert_scott(conn)
        run_update_scott(conn, inserted_id)
        run_delete_scott(conn, inserted_id)

    # Failed login attempt (1/10 probability)
    if random.random() < 0.10:
        log("INFO", "Triggering failed login attempt (1/10 probability hit)")
        run_failed_login()

    # DDL attempt as app user (1/20 probability)
    if random.random() < 0.05:
        log("INFO", "Triggering DDL attempt as app user (1/20 probability hit)")
        run_ddl_attempt(conn)


def main() -> None:
    if not APP_PASSWORD:
        log("ERROR", "APP_PASSWORD environment variable is not set - exiting")
        sys.exit(1)

    if SIMULATE_SCHEMA not in ("tvd_hr", "scott"):
        log("ERROR", f"SIMULATE_SCHEMA must be 'tvd_hr' or 'scott', got: '{SIMULATE_SCHEMA}' - exiting")
        sys.exit(1)

    log("INFO", "=" * 60)
    log("INFO", "Oracle Unified Audit Lab - Simulation started")
    log("INFO", f"Target: {APP_USER}@{DB_HOST}:{DB_PORT}/{DB_SERVICE}")
    log("INFO", f"Schema:   {SIMULATE_SCHEMA.upper()}")
    log("INFO", f"Interval: {SIMULATE_INTERVAL}s between iterations")
    log("INFO", "=" * 60)

    conn = wait_for_db()
    iteration = 0

    try:
        while not _shutdown:
            iteration += 1
            try:
                simulate_once(conn, iteration)
            except oracledb.DatabaseError as e:
                log("WARN", f"Iteration {iteration} DB error: {e} - reconnecting")
                try:
                    conn.close()
                except Exception:
                    pass
                conn = wait_for_db()

            # Sleep in small chunks to allow fast shutdown response
            for _ in range(SIMULATE_INTERVAL * 2):
                if _shutdown:
                    break
                time.sleep(0.5)

    finally:
        log("INFO", "Closing database connection")
        try:
            conn.close()
        except Exception:
            pass
        log("INFO", f"Simulation stopped after {iteration} iterations")


if __name__ == "__main__":
    main()

# EOF -------------------------------------------------------------------------
