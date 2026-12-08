-- Zyntax M3: Boarding House (MySQL 8.0.16+). Runs top to bottom on an empty server.
DROP DATABASE IF EXISTS boarding_house_db;
CREATE DATABASE boarding_house_db;
USE boarding_house_db;

-- ================= TABLES =================
CREATE TABLE user_account (
  user_id INT AUTO_INCREMENT PRIMARY KEY,
  username VARCHAR(50) NOT NULL UNIQUE,
  password_hash VARCHAR(255) NOT NULL,
  role ENUM('Admin','Staff','Tenant') NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT 1
);
CREATE TABLE tenant (
  tenant_id INT AUTO_INCREMENT PRIMARY KEY,
  user_id INT NULL UNIQUE,
  full_name VARCHAR(100) NOT NULL,
  contact_no VARCHAR(20) NOT NULL,
  email VARCHAR(100) NULL,
  is_active BOOLEAN NOT NULL DEFAULT 1,
  FOREIGN KEY (user_id) REFERENCES user_account(user_id) ON DELETE RESTRICT
);
CREATE TABLE room (
  room_id INT AUTO_INCREMENT PRIMARY KEY,
  room_no VARCHAR(10) NOT NULL UNIQUE,
  capacity TINYINT NOT NULL CHECK (capacity > 0),
  monthly_rate DECIMAL(10,2) NOT NULL CHECK (monthly_rate > 0),
  description VARCHAR(255) NULL
);
CREATE TABLE lease (
  lease_id INT AUTO_INCREMENT PRIMARY KEY,
  tenant_id INT NOT NULL,
  room_id INT NOT NULL,
  start_date DATE NOT NULL,
  end_date DATE NULL,
  deposit_amount DECIMAL(10,2) NOT NULL DEFAULT 0 CHECK (deposit_amount >= 0),
  status ENUM('Active','Ended') NOT NULL DEFAULT 'Active',
  active_tenant_id INT GENERATED ALWAYS AS (IF(status='Active', tenant_id, NULL)) STORED,
  UNIQUE KEY uq_one_active_lease (active_tenant_id),           -- Rule 2
  CHECK (end_date IS NULL OR end_date >= start_date),
  FOREIGN KEY (tenant_id) REFERENCES tenant(tenant_id) ON DELETE RESTRICT,
  FOREIGN KEY (room_id) REFERENCES room(room_id) ON DELETE RESTRICT
);
CREATE TABLE bill (
  bill_id INT AUTO_INCREMENT PRIMARY KEY,
  lease_id INT NOT NULL,
  generated_by INT NOT NULL,
  billing_month DATE NOT NULL,
  amount_due DECIMAL(10,2) NOT NULL CHECK (amount_due > 0),
  due_date DATE NOT NULL,
  status ENUM('Unpaid','Partial','Paid') NOT NULL DEFAULT 'Unpaid',
  UNIQUE KEY uq_bill_month (lease_id, billing_month),          -- Rule 3
  FOREIGN KEY (lease_id) REFERENCES lease(lease_id) ON DELETE RESTRICT,
  FOREIGN KEY (generated_by) REFERENCES user_account(user_id) ON DELETE RESTRICT
);
CREATE TABLE payment (
  payment_id INT AUTO_INCREMENT PRIMARY KEY,
  bill_id INT NOT NULL,
  received_by INT NOT NULL,
  amount DECIMAL(10,2) NOT NULL CHECK (amount > 0),
  payment_date DATE NOT NULL,
  method ENUM('Cash','GCash','Bank Transfer') NOT NULL,
  FOREIGN KEY (bill_id) REFERENCES bill(bill_id) ON DELETE RESTRICT,
  FOREIGN KEY (received_by) REFERENCES user_account(user_id) ON DELETE RESTRICT
);
CREATE TABLE late_fee (
  late_fee_id INT AUTO_INCREMENT PRIMARY KEY,
  bill_id INT NOT NULL UNIQUE,
  fee_amount DECIMAL(10,2) NOT NULL CHECK (fee_amount > 0),
  assessed_on DATE NOT NULL,
  FOREIGN KEY (bill_id) REFERENCES bill(bill_id) ON DELETE RESTRICT
);

-- ================= FUNCTIONS =================
DELIMITER $$
CREATE FUNCTION fn_bill_balance(p_bill_id INT) RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
  DECLARE v_due DECIMAL(10,2); DECLARE v_fee DECIMAL(10,2); DECLARE v_paid DECIMAL(10,2);
  SELECT amount_due INTO v_due FROM bill WHERE bill_id = p_bill_id;
  SELECT IFNULL(SUM(fee_amount),0) INTO v_fee FROM late_fee WHERE bill_id = p_bill_id;
  SELECT IFNULL(SUM(amount),0) INTO v_paid FROM payment WHERE bill_id = p_bill_id;
  RETURN IFNULL(v_due,0) + v_fee - v_paid;
END$$

CREATE FUNCTION fn_room_vacancy(p_room_id INT) RETURNS INT
READS SQL DATA
BEGIN
  DECLARE v_cap INT; DECLARE v_used INT;
  SELECT capacity INTO v_cap FROM room WHERE room_id = p_room_id;
  SELECT COUNT(*) INTO v_used FROM lease WHERE room_id = p_room_id AND status = 'Active';
  RETURN IFNULL(v_cap,0) - v_used;
END$$

-- ================= TRIGGERS =================
-- Rule 1 (BEFORE): room capacity
CREATE TRIGGER trg_lease_capacity BEFORE INSERT ON lease FOR EACH ROW
BEGIN
  IF NEW.status = 'Active' AND fn_room_vacancy(NEW.room_id) <= 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Rule 1: room is already at full capacity';
  END IF;
END$$

-- Rule 4 (BEFORE): bills only for active leases
CREATE TRIGGER trg_bill_active_lease BEFORE INSERT ON bill FOR EACH ROW
BEGIN
  IF (SELECT status FROM lease WHERE lease_id = NEW.lease_id) <> 'Active' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Rule 4: bills can only be generated for an active lease';
  END IF;
END$$

-- Rule 5 (BEFORE): payment cannot exceed remaining balance
CREATE TRIGGER trg_payment_limit BEFORE INSERT ON payment FOR EACH ROW
BEGIN
  IF NEW.amount > fn_bill_balance(NEW.bill_id) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Rule 5: payment exceeds the bill remaining balance';
  END IF;
END$$

-- Rule 6 (AFTER): auto-update bill status
CREATE TRIGGER trg_payment_status AFTER INSERT ON payment FOR EACH ROW
BEGIN
  UPDATE bill SET status = IF(fn_bill_balance(NEW.bill_id) <= 0, 'Paid', 'Partial')
  WHERE bill_id = NEW.bill_id;
END$$

-- Rule 8 (BEFORE): cannot end lease while tenant has unpaid bills
CREATE TRIGGER trg_lease_end BEFORE UPDATE ON lease FOR EACH ROW
BEGIN
  IF OLD.status = 'Active' AND NEW.status = 'Ended' AND EXISTS (
     SELECT 1 FROM bill b JOIN lease l ON l.lease_id = b.lease_id
     WHERE l.tenant_id = OLD.tenant_id AND b.status <> 'Paid') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Rule 8: tenant still has unpaid bills; lease cannot be ended';
  END IF;
END$$

-- ================= STORED PROCEDURES =================
-- Rules 3, 4: generate a monthly bill (IN + OUT)
CREATE PROCEDURE sp_generate_bill(IN p_lease_id INT, IN p_month DATE, IN p_user_id INT, OUT p_bill_id INT)
BEGIN
  DECLARE v_rate DECIMAL(10,2); DECLARE v_first DATE;
  SET v_first = DATE_SUB(p_month, INTERVAL DAYOFMONTH(p_month)-1 DAY);
  IF NOT EXISTS (SELECT 1 FROM user_account WHERE user_id = p_user_id AND role IN ('Admin','Staff') AND is_active = 1) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only active Admin/Staff can generate bills';
  END IF;
  SELECT r.monthly_rate INTO v_rate FROM lease l JOIN room r ON r.room_id = l.room_id WHERE l.lease_id = p_lease_id;
  IF v_rate IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Lease not found';
  END IF;
  IF EXISTS (SELECT 1 FROM bill WHERE lease_id = p_lease_id AND billing_month = v_first) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Rule 3: this lease is already billed for that month';
  END IF;
  INSERT INTO bill (lease_id, generated_by, billing_month, amount_due, due_date)
  VALUES (p_lease_id, p_user_id, v_first, v_rate, DATE_ADD(v_first, INTERVAL 4 DAY));
  SET p_bill_id = LAST_INSERT_ID();
END$$

-- Rules 5, 6: record a payment (IN + OUT)
CREATE PROCEDURE sp_record_payment(IN p_bill_id INT, IN p_amount DECIMAL(10,2), IN p_method VARCHAR(20),
                                   IN p_user_id INT, OUT p_new_status VARCHAR(10))
BEGIN
  IF NOT EXISTS (SELECT 1 FROM bill WHERE bill_id = p_bill_id) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Bill not found';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Rule 5: payment amount must be greater than zero';
  END IF;
  INSERT INTO payment (bill_id, received_by, amount, payment_date, method)
  VALUES (p_bill_id, p_user_id, p_amount, CURDATE(), p_method);
  SELECT status INTO p_new_status FROM bill WHERE bill_id = p_bill_id;
END$$

-- Rule 7: late fee (5% of amount due) for overdue, not-fully-paid bills; also run daily by EVENT
CREATE PROCEDURE sp_assess_late_fees(IN p_as_of DATE, OUT p_count INT)
BEGIN
  INSERT INTO late_fee (bill_id, fee_amount, assessed_on)
  SELECT b.bill_id, ROUND(b.amount_due * 0.05, 2), p_as_of FROM bill b
  WHERE b.due_date < p_as_of AND b.status <> 'Paid'
    AND NOT EXISTS (SELECT 1 FROM late_fee f WHERE f.bill_id = b.bill_id);
  SET p_count = ROW_COUNT();
END$$
DELIMITER ;

CREATE EVENT ev_daily_late_fees ON SCHEDULE EVERY 1 DAY DO CALL sp_assess_late_fees(CURDATE(), @ev_count);

-- ================= SAMPLE DATA =================
INSERT INTO user_account (username, password_hash, role) VALUES
 ('admin',  SHA2('admin123',256), 'Admin'),
 ('staff1', SHA2('staff123',256), 'Staff'),
 ('staff2', SHA2('staff123',256), 'Staff'),
 ('ana',    SHA2('tenant123',256), 'Tenant'), ('ben',  SHA2('tenant123',256), 'Tenant'),
 ('carla',  SHA2('tenant123',256), 'Tenant'), ('dan',  SHA2('tenant123',256), 'Tenant'),
 ('ella',   SHA2('tenant123',256), 'Tenant'), ('fred', SHA2('tenant123',256), 'Tenant'),
 ('gina',   SHA2('tenant123',256), 'Tenant');

INSERT INTO tenant (user_id, full_name, contact_no, email) VALUES
 (4,'Ana Reyes','0917-111-2222','ana@mail.com'), (5,'Ben Cruz','0918-333-4444','ben@mail.com'),
 (6,'Carla Dizon','0919-555-6666',NULL), (7,'Dan Villar','0920-777-8888','dan@mail.com'),
 (8,'Ella Soriano','0921-222-3333',NULL), (9,'Fred Lim','0922-444-5555','fred@mail.com'),
 (10,'Gina Tan','0923-666-7777','gina@mail.com'), (NULL,'Hector Uy','0924-888-9999',NULL),
 (NULL,'Iris Go','0925-111-0000','iris@mail.com'), (NULL,'Jun Ramos','0926-222-1111',NULL),
 (NULL,'Karen Abad','0927-333-2222','karen@mail.com');

INSERT INTO room (room_no, capacity, monthly_rate, description) VALUES
 ('R101',2,2000,'Ground floor'), ('R102',2,2500,'Ground floor'), ('R103',3,2500,'Near stairs'),
 ('R104',2,3000,'With window AC'), ('R105',4,3000,'Family room'), ('R106',2,3500,'With own bath'),
 ('R107',1,1800,'Single'), ('R108',2,2200,NULL), ('R109',3,2800,'Second floor'), ('R110',4,4000,'Premium');

INSERT INTO lease (tenant_id, room_id, start_date, deposit_amount) VALUES
 (1,1,'2026-09-01',2000),(2,2,'2026-09-01',2500),(3,3,'2026-09-15',2500),(4,4,'2026-10-01',3000),
 (5,5,'2026-10-01',3000),(6,6,'2026-10-05',3500),(7,7,'2026-10-10',1800),(8,8,'2026-10-15',2200),
 (9,9,'2026-11-01',2800),(10,10,'2026-11-01',4000);

INSERT INTO bill (lease_id, generated_by, billing_month, amount_due, due_date) VALUES
 (1,2,'2026-11-01',2000,'2026-11-05'),(2,2,'2026-11-01',2500,'2026-11-05'),(3,2,'2026-11-01',2500,'2026-11-05'),
 (4,2,'2026-11-01',3000,'2026-11-05'),(5,2,'2026-11-01',3000,'2026-11-05'),(6,2,'2026-11-01',3500,'2026-11-05'),
 (7,2,'2026-11-01',1800,'2026-11-05'),(8,2,'2026-11-01',2200,'2026-11-05'),(9,2,'2026-11-01',2800,'2026-11-05'),
 (10,2,'2026-11-01',4000,'2026-11-05');

INSERT INTO payment (bill_id, received_by, amount, payment_date, method) VALUES
 (1,2,1000,'2026-11-03','Cash'),(1,2,1000,'2026-11-04','GCash'),(2,3,1500,'2026-11-03','Cash'),
 (2,3,1000,'2026-11-05','Cash'),(3,2,2500,'2026-11-02','GCash'),(4,2,3000,'2026-11-04','Bank Transfer'),
 (5,3,3000,'2026-11-05','Cash'),(6,2,3500,'2026-11-01','GCash'),(7,3,500,'2026-11-06','Cash'),
 (8,2,1000,'2026-11-07','Cash');
-- Result: bills 1-6 Paid (via trigger), 7-8 Partial, 9-10 Unpaid

-- ================= TESTS =================
-- Helper: runs a statement that SHOULD fail and shows the error message (so the script never stops)
DELIMITER $$
CREATE PROCEDURE sp_test_expect_error(IN p_label VARCHAR(120), IN p_sql TEXT)
BEGIN
  DECLARE v_msg TEXT DEFAULT 'NO ERROR RAISED (test FAILED)';
  DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;
  SET @test_sql = p_sql;
  PREPARE st FROM @test_sql; EXECUTE st; DEALLOCATE PREPARE st;
  SELECT p_label AS test, v_msg AS result;
END$$
DELIMITER ;

-- T1 Tables: row counts of main tables (>= 10 each)
SELECT (SELECT COUNT(*) FROM user_account) users, (SELECT COUNT(*) FROM tenant) tenants,
       (SELECT COUNT(*) FROM room) rooms, (SELECT COUNT(*) FROM lease) leases,
       (SELECT COUNT(*) FROM bill) bills, (SELECT COUNT(*) FROM payment) payments;

-- T2 Rule 2 (unique active lease): tenant 1 already has an active lease
CALL sp_test_expect_error('Rule 2: second active lease for tenant 1', "INSERT INTO lease (tenant_id, room_id, start_date) VALUES (1, 10, '2026-12-01')");
-- T3 Rule 5 / CHECK: zero amount rejected by CHECK constraint
CALL sp_test_expect_error('CHECK: payment amount 0', "INSERT INTO payment (bill_id, received_by, amount, payment_date, method) VALUES (9, 2, 0, '2026-12-01', 'Cash')");

-- T4 Function fn_room_vacancy inside SELECT
SELECT room_no, capacity, fn_room_vacancy(room_id) AS vacancy FROM room;
-- T5 Function fn_bill_balance inside SELECT (balance = amount_due + late fee - payments)
SELECT bill_id, amount_due, status, fn_bill_balance(bill_id) AS balance FROM bill;

-- T6 Trigger Rule 1 (BEFORE INSERT lease): room R107 (capacity 1) is full
CALL sp_test_expect_error('Rule 1: room R107 over capacity', "INSERT INTO lease (tenant_id, room_id, start_date) VALUES (11, 7, '2026-12-01')");
-- T6b valid assignment: tenant 11 into R110 (capacity 4, 1 used) succeeds
INSERT INTO lease (tenant_id, room_id, start_date, deposit_amount) VALUES (11, 10, '2026-12-01', 4000);
SELECT room_no, fn_room_vacancy(room_id) AS vacancy FROM room WHERE room_id = 10;

-- T7 Procedure sp_generate_bill (IN/OUT): new month for lease 1
CALL sp_generate_bill(1, '2026-12-17', 2, @new_bill); SELECT @new_bill AS new_bill_id;
SELECT * FROM bill WHERE bill_id = @new_bill;               -- billing_month normalised to 2026-12-01
-- T7b Rule 3: same month again
CALL sp_test_expect_error('Rule 3: duplicate bill for month', 'CALL sp_generate_bill(1, ''2026-12-01'', 2, @x)');
-- T7c Validation: tenant-role user cannot generate bills
CALL sp_test_expect_error('Validation: Tenant user generating bill', 'CALL sp_generate_bill(2, ''2026-12-01'', 4, @x)');

-- T8 Procedure sp_record_payment + Trigger Rule 6 (AFTER INSERT): Partial then Paid
CALL sp_record_payment(@new_bill, 500, 'Cash', 2, @st); SELECT @st AS status_after_partial;
CALL sp_record_payment(@new_bill, 1500, 'GCash', 2, @st); SELECT @st AS status_after_full;
-- T8b Trigger Rule 5 (BEFORE INSERT payment): overpayment on bill 9 (balance 2800)
CALL sp_test_expect_error('Rule 5: overpayment', 'CALL sp_record_payment(9, 5000, ''Cash'', 2, @x)');
CALL sp_test_expect_error('Rule 5: amount <= 0', 'CALL sp_record_payment(9, -10, ''Cash'', 2, @x)');

-- T9 Procedure sp_assess_late_fees (Rule 7): as of 2026-12-08, bills 7-10 are overdue and unpaid
CALL sp_assess_late_fees('2026-12-08', @fees); SELECT @fees AS late_fees_created;
CALL sp_assess_late_fees('2026-12-08', @fees); SELECT @fees AS second_run_creates_none;
SELECT bill_id, amount_due, fn_bill_balance(bill_id) AS balance_with_fee FROM bill WHERE bill_id BETWEEN 7 AND 10;

-- T10 Trigger Rule 8 (BEFORE UPDATE lease): tenant 7 has an unpaid bill
CALL sp_test_expect_error('Rule 8: end lease with unpaid bill', "UPDATE lease SET status='Ended', end_date='2026-12-08' WHERE lease_id = 7");
-- T10b Tenant 1 has no unpaid bills except the December bill, which is paid -> lease can end
UPDATE lease SET status='Ended', end_date='2026-12-08' WHERE lease_id = 1;
SELECT lease_id, status, end_date FROM lease WHERE lease_id = 1;
-- T10c Rule 8: tenants cannot be removed (ON DELETE RESTRICT)
CALL sp_test_expect_error('Rule 8: delete tenant with lease', 'DELETE FROM tenant WHERE tenant_id = 2');
-- T11 Rule 4 (BEFORE INSERT bill): lease 1 is now Ended
CALL sp_test_expect_error('Rule 4: bill for ended lease', "INSERT INTO bill (lease_id, generated_by, billing_month, amount_due, due_date) VALUES (1, 2, '2027-01-01', 2000, '2027-01-05')");
