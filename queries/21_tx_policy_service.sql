-- ============================================================================
--  lifeins 업무 샘플 트랜잭션 : 21. 보전 (주소·수익자·계좌 변경, 감액, 약관대출, 해지)
--
--  BEGIN ~ ROLLBACK 한 묶음이 업무 하나다. 필요한 묶음만 골라 실행해도 된다. 저장하려면 ROLLBACK 을 COMMIT 으로 바꾼다.
--  대상 계약은 조건에 맞는 첫 계약을 자동으로 고른다. 특정 계약은 tx 를 만들 때 WHERE p.policy_no = 'P...' 로 지정한다.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- A. 주소 · 휴대폰 변경 : 이전 주소는 종료일을 넣어 이력으로 남기고, 고객변경이력과 보전이력을 함께 기록
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-15' AS biz_date, p.policy_id, p.policyholder_customer_id AS customer_id, ad.address_id, ad.address_line1 AS old_address,
       '부산광역시 해운대구 센텀로 1'::text AS new_address,
       ct.contact_id, ct.contact_value AS old_mobile, '010-0000-0000'::text AS new_mobile
FROM policy.policy p
JOIN customer.customer_address ad ON ad.customer_id = p.policyholder_customer_id AND ad.is_primary
JOIN customer.customer_contact ct ON ct.customer_id = p.policyholder_customer_id AND ct.is_primary AND ct.contact_type = '01'
WHERE p.policy_status = '01' AND p.channel_type <> '06'
ORDER BY p.policy_id LIMIT 1;

UPDATE customer.customer_address ad SET is_primary = false, valid_to = t.biz_date - 1 FROM tx t WHERE ad.address_id = t.address_id;
INSERT INTO customer.customer_address (customer_id, address_type, zip_code, region_code, address_line1, is_primary, valid_from)
SELECT t.customer_id, '01', '48058', r.region_code, t.new_address, true, t.biz_date FROM tx t
CROSS JOIN LATERAL (SELECT region_code FROM common.region WHERE sido_name = '부산광역시' ORDER BY (sigungu_name = '해운대구') DESC, region_code
    LIMIT 1) r;
UPDATE customer.customer_contact ct SET contact_value = t.new_mobile, verified_yn = 'Y', verified_at = now() FROM tx t
WHERE ct.contact_id = t.contact_id;

INSERT INTO customer.customer_change_history (customer_id, changed_at, change_type, column_name, old_value, new_value, change_channel, changed_by)
SELECT t.customer_id, now(), v.ctype, v.col, v.old_value, v.new_value, '01', current_user FROM tx t
CROSS JOIN LATERAL (VALUES ('02', 'address_line1', t.old_address, t.new_address), ('03', 'mobile_no', t.old_mobile, t.new_mobile)) v(ctype, col,
        old_value, new_value);
INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value,
        handled_by, completed_at)
SELECT t.policy_id, '08', now(), t.biz_date, '02', '01', jsonb_build_object('address', t.old_address, 'mobile_no', t.old_mobile),
       jsonb_build_object('address', t.new_address, 'mobile_no', t.new_mobile), current_user, now() FROM tx t;

SELECT ad.is_primary AS 현재주소, ad.address_line1 AS 주소, ad.valid_from AS 시작일, ad.valid_to AS 종료일 FROM tx t
JOIN customer.customer_address ad ON ad.customer_id = t.customer_id ORDER BY ad.is_primary DESC, ad.valid_from DESC;
ROLLBACK;

-- ----------------------------------------------------------------------------
-- B. 사망수익자 변경 : 기존 수익자를 종료하고 배우자 60% · 자녀 40% 로 지정. 지분 합계 100% 를 확인
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-15' AS biz_date, p.policy_id, sp.related_customer_id AS spouse_id, ch.related_customer_id AS child_id
FROM policy.policy p
JOIN customer.customer_relation sp ON sp.customer_id = p.insured_customer_id AND sp.relation_type = '01'
JOIN customer.customer_relation ch ON ch.customer_id = p.insured_customer_id AND ch.relation_type = '02'
WHERE p.policy_status = '01' AND EXISTS (SELECT 1 FROM policy.policy_party x WHERE x.policy_id = p.policy_id AND x.party_role = '04')
ORDER BY p.policy_id, ch.related_customer_id LIMIT 1;

INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value,
        handled_by, completed_at)
SELECT t.policy_id, '02', now(), t.biz_date, '02', '04',
       (SELECT jsonb_agg(jsonb_build_object('beneficiary', c.customer_name, 'share_rate', x.beneficiary_share_rate)) FROM policy.policy_party x
           JOIN customer.customer c ON c.customer_id = x.customer_id WHERE x.policy_id = t.policy_id AND x.party_role = '04' AND x.valid_to IS NULL),
       (SELECT jsonb_agg(jsonb_build_object('beneficiary', c.customer_name, 'share_rate', CASE WHEN c.customer_id = t.spouse_id THEN 60 ELSE 40 END))
           FROM customer.customer c WHERE c.customer_id IN (t.spouse_id, t.child_id)), current_user, now()
FROM tx t;
UPDATE policy.policy_party x SET valid_to = t.biz_date - 1 FROM tx t WHERE x.policy_id = t.policy_id AND x.party_role = '04' AND x.valid_to IS NULL;
INSERT INTO policy.policy_party (policy_id, customer_id, party_role, beneficiary_share_rate, beneficiary_order, relation_to_insured, valid_from)
SELECT t.policy_id, v.cid, '04', v.share, 1, v.rel, t.biz_date FROM tx t
CROSS JOIN LATERAL (VALUES (t.spouse_id, 60.00, '02'), (t.child_id, 40.00, '03')) v(cid, share, rel);

SELECT c.customer_name AS 수익자, common.fn_code_name('RELATION_TO_INSURED', x.relation_to_insured) AS 관계, x.beneficiary_share_rate AS 지분율,
       x.valid_from AS 시작일, x.valid_to AS 종료일,
       sum(x.beneficiary_share_rate) FILTER (WHERE x.valid_to IS NULL) OVER () = 100 AS "지분합계100%"
FROM tx t JOIN policy.policy_party x ON x.policy_id = t.policy_id AND x.party_role = '04' JOIN customer.customer c ON c.customer_id = x.customer_id
ORDER BY x.valid_to NULLS FIRST, x.beneficiary_share_rate DESC;
ROLLBACK;

-- ----------------------------------------------------------------------------
-- C. 자동이체 계좌 변경 : 기존 계좌를 비활성화하고 새 계좌를 등록
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-15' AS biz_date, pa.account_id, pa.policy_id, pa.customer_id, pa.bank_code AS old_bank, pa.account_no_masked AS old_account,
       pa.holder_name, '088'::text AS new_bank, '110-00-****000'::text AS new_account, 10::smallint AS new_day
FROM billing.payment_account pa JOIN policy.policy p ON p.policy_id = pa.policy_id AND p.policy_status = '01'
WHERE pa.is_active AND pa.payment_method = '01' ORDER BY pa.policy_id LIMIT 1;

UPDATE billing.payment_account pa SET is_active = false, valid_to = t.biz_date - 1 FROM tx t WHERE pa.account_id = t.account_id;
INSERT INTO billing.payment_account (policy_id, customer_id, payment_method, bank_code, bank_name, account_no_masked, holder_name, transfer_day,
        is_active, valid_from)
SELECT t.policy_id, t.customer_id, '01', t.new_bank, common.fn_code_name('BANK_CODE', t.new_bank), t.new_account, t.holder_name, t.new_day, true,
       t.biz_date FROM tx t;
INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value,
        handled_by, completed_at)
SELECT t.policy_id, '04', now(), t.biz_date, '02', '02', jsonb_build_object('bank_code', t.old_bank, 'account_no_masked', t.old_account),
       jsonb_build_object('bank_code', t.new_bank, 'account_no_masked', t.new_account), current_user, now() FROM tx t;

SELECT pa.is_active AS 사용중, pa.bank_name AS 은행, pa.account_no_masked AS 계좌, pa.transfer_day AS 이체일, pa.valid_from AS 시작일,
       pa.valid_to AS 종료일 FROM tx t JOIN billing.payment_account pa ON pa.policy_id = t.policy_id ORDER BY pa.valid_from DESC;
ROLLBACK;

-- ----------------------------------------------------------------------------
-- D. 주계약 감액 : 가입금액과 보험료를 절반으로 줄이고, 줄어든 비율만큼 해약환급금을 돌려준다
--    이 DB 는 환급금을 '납입누계 × 환급률'로 계산하므로 납입누계도 같은 비율로 줄인다
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-15' AS biz_date, p.policy_id, p.main_sum_assured AS old_sa, p.premium_amount AS old_premium, pc.policy_coverage_id,
       pc.premium AS old_main_premium, 0.5::numeric AS keep_rate,
       policy.fn_estimate_surrender_value(p.policy_id, DATE '2026-09-15') AS surrender_value, pa.bank_code, pa.account_no_masked
FROM policy.policy p
JOIN policy.policy_coverage pc ON pc.policy_id = p.policy_id AND pc.coverage_status = '01'
JOIN product.coverage c ON c.coverage_id = pc.coverage_id AND c.coverage_type = '01'
JOIN billing.payment_account pa ON pa.policy_id = p.policy_id AND pa.is_active
-- 출재 계약이면 reinsurance.cession 의 출재금액도 다시 계산해야 한다
WHERE p.policy_status = '01' AND p.product_id = 1 AND p.main_sum_assured = 100000000 AND p.cash_value > 0
ORDER BY p.policy_id LIMIT 1;

-- 같은 계약의 동시 처리를 막는다
SELECT p.policy_id FROM policy.policy p JOIN tx t ON t.policy_id = p.policy_id FOR UPDATE OF p;
UPDATE policy.policy_coverage pc SET sum_assured = pc.sum_assured * t.keep_rate, premium = round(pc.premium * t.keep_rate, -1) FROM tx t
WHERE pc.policy_coverage_id = t.policy_coverage_id;
UPDATE policy.policy p
   SET main_sum_assured = t.old_sa * t.keep_rate, premium_amount = s.premium,
       annualized_premium = s.premium * CASE p.payment_frequency WHEN '01' THEN 12 WHEN '02' THEN 4 WHEN '03' THEN 2 ELSE 1 END,
       cash_value = round(t.surrender_value * t.keep_rate), accumulated_premium = round(p.accumulated_premium * t.keep_rate), updated_at = now()
  FROM tx t CROSS JOIN LATERAL (SELECT sum(pc.premium) AS premium FROM policy.policy_coverage pc
      WHERE pc.policy_id = t.policy_id AND pc.coverage_status = '01') s
 WHERE p.policy_id = t.policy_id;
INSERT INTO billing.premium_refund (policy_id, refund_type, refund_amount, requested_at, refund_status, bank_code, account_no_masked)
SELECT t.policy_id, '04', round(t.surrender_value * (1 - t.keep_rate)), now(), '01', t.bank_code, t.account_no_masked FROM tx t;
INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value,
        handled_by, completed_at)
SELECT t.policy_id, '05', now(), t.biz_date, '02', '04', jsonb_build_object('main_sum_assured', t.old_sa, 'premium_amount', t.old_premium),
       jsonb_build_object('main_sum_assured', p.main_sum_assured, 'premium_amount', p.premium_amount), current_user, now()
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id;

SELECT p.policy_no AS 증권번호, t.old_sa AS 변경전가입금액, p.main_sum_assured AS 변경후가입금액, t.old_premium AS 변경전보험료,
       p.premium_amount AS 변경후보험료, t.surrender_value AS 감액전환급금, r.refund_amount AS 감액환급금
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id JOIN billing.premium_refund r ON r.policy_id = t.policy_id AND r.refund_type = '04';
ROLLBACK;

-- ----------------------------------------------------------------------------
-- E. 약관대출 실행 : 해약환급금의 80% 에서 기존 대출을 뺀 한도 안에서만 실행하고 전표까지 기록
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-15' AS biz_date, p.policy_id, p.org_id, 3000000::numeric AS request_amount, 0.8::numeric AS limit_rate,
       5.05::numeric AS interest_rate,
       policy.fn_estimate_surrender_value(p.policy_id, DATE '2026-09-15') AS surrender_value,
       (SELECT COALESCE(sum(l.outstanding_balance + l.accrued_interest), 0) FROM policy.policy_loan l
           WHERE l.policy_id = p.policy_id AND l.loan_status IN ('01','03')) AS existing_loan,
       nextval(pg_get_serial_sequence('policy.policy_loan', 'loan_id')) AS loan_id
FROM policy.policy p WHERE p.policy_status IN ('01','02') AND p.cash_value BETWEEN 5000000 AND 8000000 ORDER BY p.policy_id LIMIT 1;

INSERT INTO policy.policy_loan (loan_id, loan_no, policy_id, loan_date, loan_amount, interest_rate, outstanding_balance, accrued_interest,
        loan_status, last_interest_date)
SELECT t.loan_id, 'L' || to_char(t.biz_date, 'YYYYMM') || lpad(t.loan_id::text, 9, '0'), t.policy_id, t.biz_date, t.request_amount, t.interest_rate,
       t.request_amount, 0, '01', t.biz_date
-- 한도를 넘으면 0건이 되어 아래 단계도 진행되지 않는다
FROM tx t WHERE t.request_amount <= floor(t.surrender_value * t.limit_rate - t.existing_loan);
INSERT INTO policy.policy_loan_transaction (loan_id, policy_id, txn_at, txn_type, amount, balance_after, channel_code)
SELECT l.loan_id, l.policy_id, t.biz_date::timestamp + interval '15 hours', '01', l.loan_amount, l.outstanding_balance, '02' FROM tx t
JOIN policy.policy_loan l ON l.loan_id = t.loan_id;
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type,
        source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT t.biz_date, 'DEMO-L' || t.loan_id, v.line_no, v.acct, v.dr, v.cr, 'LOAN', 'LOAN_TXN', l.loan_id, l.policy_id, t.org_id,
       '약관대출 실행 ' || l.loan_no, 'Y', now()
FROM tx t JOIN policy.policy_loan l ON l.loan_id = t.loan_id
CROSS JOIN LATERAL (VALUES (1, '1310', l.loan_amount, 0), (2, '1110', 0, l.loan_amount)) v(line_no, acct, dr, cr);

SELECT t.surrender_value AS 해약환급금, floor(t.surrender_value * t.limit_rate - t.existing_loan) AS 대출가능액, t.request_amount AS 신청액,
       l.loan_no AS 대출번호, l.outstanding_balance AS 잔액, CASE WHEN l.loan_id IS NULL THEN '한도 초과로 거절' ELSE '실행' END AS 결과
FROM tx t LEFT JOIN policy.policy_loan l ON l.loan_id = t.loan_id;
ROLLBACK;

-- ----------------------------------------------------------------------------
-- F. 약관대출 일부상환 : 이자를 먼저 받고 나머지를 원금에 충당
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-15' AS biz_date, l.loan_id, l.policy_id, p.org_id, l.outstanding_balance AS old_balance, 1000000::numeric AS pay_amount,
       round(l.accrued_interest
             + l.outstanding_balance * l.interest_rate / 100 * (DATE '2026-09-15' - COALESCE(l.last_interest_date, l.loan_date)) / 365) AS interest
FROM policy.policy_loan l JOIN policy.policy p ON p.policy_id = l.policy_id WHERE l.loan_status = '01' AND l.outstanding_balance > 2000000
ORDER BY l.loan_id LIMIT 1;

INSERT INTO policy.policy_loan_transaction (loan_id, policy_id, txn_at, txn_type, amount, balance_after, channel_code)
SELECT t.loan_id, t.policy_id, t.biz_date::timestamp + v.at, v.ttype, v.amt, v.bal, '02'
FROM tx t CROSS JOIN LATERAL (VALUES (interval '15 hours', '03', LEAST(t.interest, t.pay_amount), t.old_balance),
        (interval '15 hours 1 minute', '02', GREATEST(0, t.pay_amount - t.interest), t.old_balance - GREATEST(0, t.pay_amount - t.interest))) v(at,
        ttype, amt, bal)
WHERE v.amt > 0;
UPDATE policy.policy_loan l
SET outstanding_balance = t.old_balance - GREATEST(0, t.pay_amount - t.interest), accrued_interest = GREATEST(0, t.interest - t.pay_amount),
    last_interest_date = t.biz_date FROM tx t WHERE l.loan_id = t.loan_id;
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type,
        source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT t.biz_date, 'DEMO-R' || t.loan_id, v.line_no, v.acct, v.dr, v.cr, 'LOAN', 'LOAN_TXN', t.loan_id, t.policy_id, t.org_id, '약관대출 상환',
       'Y', now()
FROM tx t CROSS JOIN LATERAL (VALUES (1, '1110', t.pay_amount, 0), (2, '4220', 0, LEAST(t.interest, t.pay_amount)),
        (3, '1310', 0, GREATEST(0, t.pay_amount - t.interest))) v(line_no, acct, dr, cr) WHERE v.dr + v.cr > 0;

SELECT l.loan_no AS 대출번호, t.old_balance AS 상환전잔액, t.pay_amount AS 입금액, t.interest AS 이자충당, t.pay_amount - t.interest AS 원금충당,
       l.outstanding_balance AS 상환후잔액 FROM tx t JOIN policy.policy_loan l ON l.loan_id = t.loan_id;
ROLLBACK;

-- ----------------------------------------------------------------------------
-- G. 해지 : 해약환급금 계산 → 약관대출 상계 → 계약·담보·출재 종료 → 전표
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-15' AS biz_date, p.policy_id, p.org_id, policy.fn_estimate_surrender_value(p.policy_id, DATE '2026-09-15') AS surrender_value,
       l.loan_id, l.outstanding_balance AS loan_principal, l.accrued_interest AS loan_interest, pa.bank_code, pa.account_no_masked
FROM policy.policy p
JOIN policy.policy_loan l ON l.policy_id = p.policy_id AND l.loan_status = '01'
JOIN billing.payment_account pa ON pa.policy_id = p.policy_id AND pa.is_active
WHERE p.policy_status = '01'
  AND NOT EXISTS (SELECT 1 FROM policy.policy_loan x WHERE x.policy_id = p.policy_id AND x.loan_id <> l.loan_id AND x.loan_status IN ('01','03'))
ORDER BY p.policy_id LIMIT 1;

SELECT p.policy_id FROM policy.policy p JOIN tx t ON t.policy_id = p.policy_id FOR UPDATE OF p;
INSERT INTO policy.surrender (policy_id, surrender_date, surrender_type, reserve_amount, surrender_charge, loan_offset_amount, unpaid_premium_offset,
        paid_amount, paid_at, bank_code, account_no_masked, reason_code)
SELECT t.policy_id, t.biz_date, '01', round(p.accumulated_premium * f.reserve_rate),
       GREATEST(0, round(p.accumulated_premium * f.reserve_rate) - t.surrender_value), t.loan_principal + t.loan_interest, 0,
       GREATEST(0, t.surrender_value - t.loan_principal - t.loan_interest), t.biz_date::timestamp + interval '17 hours', t.bank_code,
       t.account_no_masked, '01'
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id
JOIN product.reserve_factor f ON f.product_version_id = p.product_version_id AND f.insurance_term = p.insurance_term AND f.payment_term = p.payment_term
  AND f.policy_year = LEAST(40, extract(year FROM age(t.biz_date, p.effective_date))::int + 1);

INSERT INTO policy.policy_loan_transaction (loan_id, policy_id, txn_at, txn_type, amount, balance_after, channel_code) SELECT t.loan_id, t.policy_id,
       t.biz_date::timestamp + interval '17 hours', '05', t.loan_principal + t.loan_interest, 0, '04' FROM tx t;
UPDATE policy.policy_loan l SET outstanding_balance = 0, accrued_interest = 0, loan_status = '04', repaid_date = t.biz_date FROM tx t
WHERE l.loan_id = t.loan_id;
-- 트리거가 상태이력을 남긴다
UPDATE policy.policy p SET policy_status = '04', termination_date = t.biz_date, termination_reason_code = '01', cash_value = 0 FROM tx t
WHERE p.policy_id = t.policy_id;
UPDATE policy.policy_coverage pc SET coverage_status = '02', coverage_end_date = t.biz_date FROM tx t
WHERE pc.policy_id = t.policy_id AND pc.coverage_status = '01';
UPDATE reinsurance.cession ce SET cession_status = '02' FROM tx t WHERE ce.policy_id = t.policy_id AND ce.cession_status = '01';
UPDATE billing.payment_account pa SET is_active = false, valid_to = t.biz_date FROM tx t WHERE pa.policy_id = t.policy_id AND pa.is_active;
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type,
        source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT t.biz_date, 'DEMO-S' || t.policy_id, v.line_no, v.acct, v.dr, v.cr, 'BILLING', 'SURRENDER', s.surrender_id, t.policy_id, t.org_id,
       '해약환급금 지급(대출 상계)', 'Y', now()
FROM tx t JOIN policy.surrender s ON s.policy_id = t.policy_id
CROSS JOIN LATERAL (VALUES (1, '5510', s.paid_amount + s.loan_offset_amount, 0), (2, '1310', 0, t.loan_principal), (3, '4220', 0, t.loan_interest),
        (4, '1110', 0, s.paid_amount)) v(line_no, acct, dr, cr) WHERE v.dr + v.cr > 0;

SELECT p.policy_no AS 증권번호, common.fn_code_name('POLICY_STATUS', p.policy_status) AS 상태, s.reserve_amount AS 책임준비금,
       s.surrender_charge AS 해약공제, t.surrender_value AS 해약환급금, s.loan_offset_amount AS 대출상계, s.paid_amount AS 실지급액 FROM tx t
JOIN policy.policy p ON p.policy_id = t.policy_id JOIN policy.surrender s ON s.policy_id = t.policy_id;
SELECT j.line_no AS 행, a.account_name AS 계정, j.debit_amount AS 차변, j.credit_amount AS 대변 FROM tx t
JOIN accounting.journal_entry j ON j.journal_no = 'DEMO-S' || t.policy_id AND j.entry_date = DATE '2026-09-15'
JOIN accounting.gl_account a USING (account_code) ORDER BY j.line_no;
SELECT common.fn_code_name('POLICY_STATUS', h.old_status) AS 이전상태, common.fn_code_name('POLICY_STATUS', h.new_status) AS 이후상태,
       h.reason_detail AS 사유, h.changed_by AS 처리자 FROM tx t JOIN policy.policy_status_history h ON h.policy_id = t.policy_id
ORDER BY h.changed_at DESC LIMIT 1;
ROLLBACK;
