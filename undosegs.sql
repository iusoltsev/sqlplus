--
-- Undo space estimation and reqiurements from V$UNDOSTAT
--

set verify off lines 300 pages 30

col INS for 999
col username for a15
col UNDO_RETENTION_PARAM for a20
col used_ublk for a20
col used_urec for a20

@@sysdate

--select tablespace_name, count(distinct segment_name) as segs, round(sum(bytes/1024/1024/1024)) as gb, sum(blocks), count(*) from DBA_UNDO_EXTENTS group by tablespace_name;
/***
SELECT s.inst_id INS, s.sid,
       s.serial#,
       s.username,
       u.segment_name,
       count(u.extent_id) "Extent Count",
       t.used_ublk,
       t.used_urec,
       s.program, s.action
  FROM gv$session s, gv$transaction t, dba_undo_extents u
 WHERE s.taddr = t.addr
   and s.inst_id = t.inst_id
   and u.segment_name like '_SYSSMU' || t.xidusn || '_%$'
   and u.status = 'ACTIVE'
 GROUP BY s.inst_id, s.sid,
          s.serial#,
          s.username,
          u.segment_name,
          t.used_ublk,
          t.used_urec,
          s.program, s.action
 ORDER BY t.used_ublk desc,
          t.used_urec desc,
          s.sid,
          s.serial#,
          s.username,
          s.program
fetch first nvl('&1',10) rows only
***/
/*
select c.*,
--       (select SES_ADDR from gv$transaction t where c.segment_name like '_SYSSMU' || t.xidusn || '_%$') as tx
(select listagg(distinct utl_raw.cast_to_varchar2(SES_ADDR),';') from gv$transaction t where c.segment_name like '_SYSSMU' || t.xidusn || '_%$') as tx
  from (select TABLESPACE_NAME,
               segment_name,
               status,
               round(sum(bytes) / 1024 / 1024) as MB,
               round(ratio_to_report(sum(bytes)) over() * 100) as pct
          from dba_undo_extents u
--         where TABLESPACE_NAME = 'UNDOTBS4'
         group by segment_name, status, TABLESPACE_NAME
         order by sum(bytes) desc
         fetch first nvl('&1',10) rows only) c
*/

select TABLESPACE_NAME, ACTIVE_GB, UNEXPIRED_GB, EXPIRED_GB
, REGEXP_SUBSTR(GB_MAX, '([0-9]+)-', 1, 1, NULL, 1) - (nvl(ACTIVE_GB,0) + nvl(UNEXPIRED_GB,0) + nvl(EXPIRED_GB,0)) as FREE
, GB_MAX from (
SELECT TABLESPACE_NAME
      , round(ACTIVE / 1024 / 1024 / 1024) as ACTIVE_GB
      , round(UNEXPIRED / 1024 / 1024 / 1024) as UNEXPIRED_GB
      , round(EXPIRED / 1024 / 1024 / 1024) as EXPIRED_GB--round(u.bytes / 1024 / 1024 / 1024) as GB
      ,(select round(sum(decode(hc.ktfbhccval, 0, ts.blocksize * hc.ktfbhcsz, NULL)/1024/1024/1024))||'-'
             ||round(sum(decode(hc.ktfbhccval, 0, ts.blocksize * hc.ktfbhcmaxsz, NULL)/1024/1024/1024))
          from sys.file$ f, sys.x$ktfbhc hc, sys.ts$ ts
         where f.spare1 is NOT NULL
           and f.file# = hc.ktfbhcafno
           and hc.ktfbhctsn = ts.ts#
           and ts.name = tablespace_name) as GB_MAX
 FROM (
    SELECT TABLESPACE_NAME, status, bytes 
    FROM dba_undo_extents
)
PIVOT (
    SUM(bytes) 
    FOR status IN ('ACTIVE' AS ACTIVE, 'UNEXPIRED' AS UNEXPIRED, 'EXPIRED' AS EXPIRED)
));


with q as (
select--+ materialize
       listagg(distinct t.xidusn, ', ') xidusn,
       nvl(ps.qcinst_id, s.inst_id) INST_ID,
       nvl(ps.qcsid, s.sid) sid,
       nvl(ps.qcserial#, s.serial#) serial#
FROM gv$session s, gv$transaction t, gv$px_session ps
 WHERE s.taddr = t.addr
   and s.inst_id = t.inst_id
   and s.inst_id = ps.inst_id(+)
   and s.sid = ps.sid(+)
   and s.serial# = ps.serial#(+)
 GROUP BY nvl(ps.qcinst_id, s.inst_id),
          nvl(ps.qcsid, s.sid),
          nvl(ps.qcserial#, s.serial#)
)
, q1 as (select--+ materialize
 tablespace_name, nvl(sum(MAXBLOCKS),1) sumblocks
 from dba_data_files
group by tablespace_name)
, q2 as (select--+ materialize
 q.INST_ID, q.sid, q.serial#, tablespace_name, sumblocks from
       dba_rollback_segs u
       join q on u.segment_name like '_SYSSMU' || to_number(REGEXP_SUBSTR(q.xidusn, '\d+'))||'_%$' and u.status = 'ONLINE'
       join q1 using (tablespace_name))
--select * from q2
SELECT min(s.LOGON_TIME) LOGON_TIME,
       min(t.START_TIME) TX_STIME,
--       listagg(distinct t.xidusn, ', ') xidusn,
       nvl(ps.qcinst_id, s.inst_id) INST,
       nvl(ps.qcsid, s.sid) sid,
       nvl(ps.qcserial#, s.serial#) serial#,
       count(distinct s.inst_id || '*' || s.sid) px,
       s.username,
       REGEXP_SUBSTR(client_identifier, '.+\#') client_id,
       s.action,
       sum(t.used_ublk),
       sum(t.used_urec),
       q2.tablespace_name TABLESPACE,
       round(sum(t.used_ublk)/q2.sumblocks*100, 2) undo_ts_pct,
       (select listagg(distinct TOP_LEVEL_CALL_NAME, '; ') from gv$active_session_history where (inst_id, session_id, session_serial#) in ((nvl(ps.qcinst_id, s.inst_id), nvl(ps.qcsid, s.sid), nvl(ps.qcserial#, s.serial#))) and sample_time > sysdate - &1/24/60/60) TOP_LEVEL_CALL_NAME,
       nvl(s.sql_id, s.PREV_SQL_ID) sql_id,
       substr(trim(replace(replace(replace(sql_text, chr(10)), chr(13)), chr(9))), 1, 100) as sql_text
  FROM gv$session s, gv$transaction t, gv$px_session ps, gv$sqlarea sa, q2
 WHERE s.taddr = t.addr
   and s.inst_id = t.inst_id
   and s.inst_id = ps.inst_id(+)
   and s.sid = ps.sid(+)
   and s.serial# = ps.serial#(+)
   and s.inst_id = sa.inst_id(+)
   and nvl(s.sql_id, s.PREV_SQL_ID) = sa.sql_id(+)
   and nvl(ps.qcinst_id, s.inst_id) = q2.inst_id
   and nvl(ps.qcsid, s.sid)         = q2.sid
   and nvl(ps.qcserial#, s.serial#) = q2.serial#
 GROUP BY nvl(ps.qcinst_id, s.inst_id),
          nvl(ps.qcsid, s.sid),
          nvl(ps.qcserial#, s.serial#),
          s.username,
          REGEXP_SUBSTR(client_identifier, '.+\#'),
          nvl(s.sql_id, s.PREV_SQL_ID),
          s.action,
          substr(trim(replace(replace(replace(sql_text, chr(10)), chr(13)), chr(9))), 1, 100)
       ,q2.tablespace_name
       ,q2.sumblocks
having sum(t.used_ublk) > 1e3 or sum(t.used_urec) > 1e3
 ORDER BY sum(t.used_ublk) desc, sum(t.used_urec) desc
 fetch first nvl('&1', 10) rows only
/
/*
WITH 
  FUNCTION sumblocks(v_xidusn IN varchar2) RETURN NUMBER IS
    blocks number;
    n_xidusn NUMBER := to_number(REGEXP_SUBSTR(v_xidusn, '\d+'));
  BEGIN
select nvl(sum(MAXBLOCKS),1) into blocks
 from dba_data_files where tablespace_name in
      (select distinct tablespace_name from
       dba_undo_extents u
       WHERE u.segment_name like '_SYSSMU' || n_xidusn 
       || '_%$'
       and u.status = 'ACTIVE');
RETURN blocks;
  END;
SELECT min(s.LOGON_TIME) LOGON_TIME,
       min(t.START_TIME) TX_STIME,
       listagg(distinct t.xidusn, ', ') xidusn,
       nvl(ps.qcinst_id, s.inst_id) INST,
       nvl(ps.qcsid, s.sid) sid,
       nvl(ps.qcserial#, s.serial#) serial#,
       count(distinct s.inst_id || '*' || s.sid) px,
       s.username,
       REGEXP_SUBSTR(client_identifier, '.+\#') client_id,
       s.action,
       sum(t.used_ublk),
       sum(t.used_urec),
       round(sum(t.used_ublk)/sumblocks(listagg(distinct t.xidusn, '; '))*100) undo_ts_pct,
       nvl(s.sql_id, s.PREV_SQL_ID) sql_id,
       substr(trim(replace(replace(replace(sql_text, chr(10)), chr(13)), chr(9))), 1, 100) as sql_text
  FROM gv$session s, gv$transaction t, gv$px_session ps, gv$sqlarea sa
 WHERE s.taddr = t.addr
   and s.inst_id = t.inst_id
   and s.inst_id = ps.inst_id(+)
   and s.sid = ps.sid(+)
   and s.serial# = ps.serial#(+)
   and s.inst_id = sa.inst_id(+)
   and nvl(s.sql_id, s.PREV_SQL_ID) = sa.sql_id(+)
 GROUP BY nvl(ps.qcinst_id, s.inst_id),
          nvl(ps.qcsid, s.sid),
          nvl(ps.qcserial#, s.serial#),
          s.username,
          REGEXP_SUBSTR(client_identifier, '.+\#'),
          nvl(s.sql_id, s.PREV_SQL_ID),
          s.action,
          substr(trim(replace(replace(replace(sql_text, chr(10)), chr(13)), chr(9))), 1, 100)
having sum(t.used_ublk) > 1e3 or sum(t.used_urec) > 1e3
 ORDER BY sum(t.used_ublk) desc, sum(t.used_urec) desc
 fetch first nvl('&1', 10) rows only
*/
set verify on
