//! A synthetic, Quicken-shaped database for tests. Only the tables and
//! columns the tools read, with the edge cases they must handle: splits, a
//! transfer, a report-excluded row, an uncategorized split, a missing posted
//! date and both sides of a month boundary. Modeled on the fixture in
//! dweekly/quicken-mac-mcp (MIT). No real financial data.

const std = @import("std");
const sqlite = @import("sqlite.zig");

/// Core Data timestamps used below (seconds since 2001-01-01 UTC):
///   726969600 = 2024-01-15   727401600 = 2024-01-20   727574400 = 2024-01-22
///   728352000 = 2024-01-31   728434800 = 2024-01-31 23:00
///   728438400 = 2024-02-01   724291200 = 2023-12-15   723859200 = 2023-12-10
///   723427200 = 2023-12-05
pub const unlocked_sql =
    \\CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
    \\INSERT INTO Z_PRIMARYKEY VALUES (16, 'CashFlowTransactionEntry', 0, 0), (76, 'CategoryTag', 75, 0), (77, 'UserTag', 75, 0),
    \\  (79, 'Transaction', 0, 0), (80, 'CashFlowTransaction', 79, 0), (82, 'SmartCashFlowTransaction', 79, 0);
    \\
    \\CREATE TABLE ZACCOUNT (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZACTIVE INTEGER, ZCLOSED INTEGER,
    \\  ZONLINEBANKINGLEDGERBALANCEDATE TIMESTAMP, ZONLINEBANKINGLEDGERBALANCEAMOUNT DECIMAL,
    \\  ZNAME VARCHAR, ZTYPENAME VARCHAR, ZCURRENCY VARCHAR);
    \\INSERT INTO ZACCOUNT VALUES
    \\  (1, 1, 1, 0, 728352000, 1234.56, 'Everyday Checking', 'CHECKING', 'USD'),
    \\  (2, 1, 1, 0, NULL, NULL, 'Rewards Card', 'CREDITCARD', 'USD'),
    \\  (3, 1, 0, 1, NULL, NULL, 'Old Savings', 'SAVINGS', 'USD'),
    \\  (4, 1, 1, 0, NULL, NULL, 'Travel Card', 'CREDITCARD', 'EUR'),
    \\  (5, 1, 1, 0, NULL, NULL, 'Brokerage', 'BROKERAGEOTHER', 'USD');
    \\
    \\CREATE TABLE ZTAG (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZTYPE INTEGER, ZPARENTCATEGORY INTEGER,
    \\  ZINTERNALNAME VARCHAR, ZNAME VARCHAR);
    \\INSERT INTO ZTAG VALUES
    \\  (10, 76, 1, NULL, 'food', 'Food & Dining'),
    \\  (11, 76, 1, 10, 'groceries', 'Groceries'),
    \\  (12, 76, 1, 10, 'restaurants', 'Restaurants'),
    \\  (13, 76, 2, NULL, 'salary', 'Salary'),
    \\  (14, 77, NULL, NULL, NULL, 'vacation'),
    \\  -- Quicken's built-in groups have type 0; business categories are types 3 and 4.
    \\  (15, 76, 0, NULL, 'Transfer', 'Transfer'),
    \\  (16, 76, 0, 15, 'Credit Card Payment', 'Credit Card Payment'),
    \\  (17, 76, 0, NULL, 'Adjustment', 'Adjustment'),
    \\  (18, 76, 3, NULL, 'consulting', 'Consulting Costs'),
    \\  (19, 76, 4, NULL, 'client fees', 'Client Fees'),
    \\  -- A third level: Food & Dining > Groceries > Organic.
    \\  (20, 76, 1, 11, 'organic', 'Organic'),
    \\  (21, 76, 0, NULL, 'Uncategorized', 'Uncategorized');
    \\
    \\CREATE TABLE ZUSERPAYEE (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZINTERNALNAME VARCHAR, ZNAME VARCHAR);
    \\INSERT INTO ZUSERPAYEE VALUES (20, 1, NULL, 'Whole Foods'), (21, 1, NULL, 'Café Luna'),
    \\  (22, 1, NULL, 'ACME Corp'), (23, 1, NULL, 'Transfer to Savings'), (24, 1, NULL, 'Boulangerie Paul'),
    \\  (25, 1, NULL, 'Card Services'),
    \\  -- Merged into Whole Foods in Quicken, which keeps the row.
    \\  (26, 1, NULL, 'WHOLEFDS MKT #10234');
    \\
    \\CREATE TABLE ZTRANSACTION (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZEXCLUDEFROMREPORTS INTEGER,
    \\  ZACCOUNT INTEGER, ZSENDACCOUNT INTEGER, ZTARGETACCOUNT INTEGER, ZUSERPAYEE INTEGER,
    \\  ZENTEREDDATE TIMESTAMP, ZPOSTEDDATE TIMESTAMP, ZNOTE VARCHAR);
    \\INSERT INTO ZTRANSACTION VALUES
    \\  (100, 80, 0, 1, NULL, NULL, 20, 726969600, 726969600, 'weekly shop'),
    \\  (101, 80, 0, 2, NULL, NULL, 21, 728434800, 728434800, NULL),
    \\  (102, 80, 0, 1, NULL, NULL, 22, 726969600, 726969600, 'January pay'),
    \\  (103, 80, 0, 1, NULL, 3, 23, 727401600, 727401600, NULL),
    \\  (104, 80, NULL, 2, NULL, NULL, 20, 727401600, NULL, NULL),
    \\  (105, 80, 1, 1, NULL, NULL, 21, 727574400, 727574400, NULL),
    \\  (106, 80, 0, 1, NULL, NULL, 20, 728438400, 728438400, NULL),
    \\  -- A scheduled reminder, not a real transaction.
    \\  (107, 82, 0, 1, NULL, NULL, 20, 728352000, 728352000, 'monthly rent reminder'),
    \\  -- In euros, before every other row.
    \\  (108, 80, 0, 4, NULL, NULL, 24, 724291200, 724291200, NULL),
    \\  -- A card bill paid from checking and a balance adjustment: not spending.
    \\  (109, 80, 0, 1, NULL, NULL, 25, 723859200, 723859200, NULL),
    \\  (110, 80, 0, 1, NULL, NULL, NULL, 723859200, 723859200, NULL),
    \\  -- Spending on a third-level category and directly on a top-level one,
    \\  -- then a refund on the card.
    \\  (111, 80, 0, 1, NULL, NULL, 20, 723427200, 723427200, NULL),
    \\  (112, 80, 0, 2, NULL, NULL, 21, 723427200, 723427200, 'refund'),
    \\  -- March: money in with no category. A deposit in checking may be income;
    \\  -- on a card it is a payment or a credit, never income.
    \\  (113, 80, 0, 1, NULL, NULL, NULL, 731764800, 731764800, NULL),
    \\  (114, 80, 0, 2, NULL, NULL, NULL, 731764800, 731764800, NULL),
    \\  (115, 80, 0, 2, NULL, NULL, NULL, 731764800, 731764800, NULL);
    \\
    \\CREATE TABLE ZCASHFLOWTRANSACTIONENTRY (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZCATEGORYTAG INTEGER,
    \\  ZPARENT INTEGER, ZAMOUNT DECIMAL, ZNOTE VARCHAR, ZTRANSFER VARCHAR);
    \\INSERT INTO ZCASHFLOWTRANSACTIONENTRY VALUES
    \\  (1000, 16, 11, 100, -80.0, NULL, NULL),
    \\  (1001, 16, 12, 100, -20.0, 'coffee beans', NULL),
    \\  (1002, 16, 12, 101, -45.5, NULL, ''),
    \\  (1003, 16, 13, 102, 3000.0, NULL, NULL),
    \\  (1004, 16, NULL, 103, -500.0, NULL, NULL),
    \\  (1005, 16, NULL, 104, -12.25, NULL, NULL),
    \\  (1006, 16, 12, 105, -30.0, NULL, NULL),
    \\  (1007, 16, 11, 106, -60.0, NULL, NULL),
    \\  (1008, 16, 11, 107, -999.0, NULL, NULL),
    \\  (1009, 16, 12, 108, -40.0, NULL, NULL),
    \\  (1010, 16, 16, 109, -200.0, NULL, NULL),
    \\  (1011, 16, 17, 110, -5.0, NULL, NULL),
    \\  (1012, 16, 20, 111, -30.0, NULL, NULL),
    \\  (1013, 16, 12, 112, 15.0, NULL, NULL),
    \\  (1014, 16, 10, 111, -7.0, NULL, NULL),
    \\  (1015, 16, NULL, 113, 250.0, NULL, NULL),
    \\  (1016, 16, 21, 114, 75.0, NULL, NULL),
    \\  (1017, 16, NULL, 115, 20.0, NULL, NULL);
    \\
    \\-- Investments: a position is one security in one account, held as lots.
    \\CREATE TABLE ZSECURITY (Z_PK INTEGER PRIMARY KEY, ZNAME VARCHAR, ZTICKER VARCHAR, ZSHARESPERCONTRACT DECIMAL);
    \\INSERT INTO ZSECURITY VALUES (30, 'Acme Index Fund', 'ACMEX', 0), (31, 'Private Bond', NULL, 0),
    \\  (32, 'Sold Out Corp', 'SOLD', 0);
    \\CREATE TABLE ZPOSITION (Z_PK INTEGER PRIMARY KEY, ZACCOUNT INTEGER, ZSECURITY INTEGER);
    \\INSERT INTO ZPOSITION VALUES (40, 5, 30), (41, 5, 31), (42, 5, 32);
    \\CREATE TABLE ZLOT (Z_PK INTEGER PRIMARY KEY, ZPOSITION INTEGER, ZLATESTUNITS DECIMAL, ZLATESTCOSTBASIS DECIMAL);
    \\INSERT INTO ZLOT VALUES
    \\  (50, 40, 10.0, 1000.0), (51, 40, 5.0, 600.0),
    \\  -- A lot that was sold: no units left.
    \\  (52, 40, 0.0, 0.0),
    \\  (53, 41, 2.0, 0.0),
    \\  (54, 42, 0.0, 0.0);
    \\CREATE TABLE ZSECURITYQUOTE (Z_PK INTEGER PRIMARY KEY, ZSECURITY INTEGER, ZQUOTEDATE TIMESTAMP, ZCLOSINGPRICE DECIMAL);
    \\INSERT INTO ZSECURITYQUOTE VALUES (60, 30, 726969600, 100.0), (61, 30, 728438400, 120.0),
    \\  (62, 32, 728438400, 9.0);
    \\
    \\-- Check numbers and reconcile status (2 reconciled, 1 cleared, 0 or NULL
    \\-- neither). Quicken stores "no check number" as NULL or as ''.
    \\ALTER TABLE ZTRANSACTION ADD COLUMN ZCHECKNUMBER VARCHAR;
    \\ALTER TABLE ZTRANSACTION ADD COLUMN ZRECONCILESTATUS INTEGER;
    \\UPDATE ZTRANSACTION SET ZCHECKNUMBER = '1042', ZRECONCILESTATUS = 2 WHERE Z_PK = 100;
    \\UPDATE ZTRANSACTION SET ZCHECKNUMBER = '', ZRECONCILESTATUS = 1 WHERE Z_PK = 101;
    \\UPDATE ZTRANSACTION SET ZRECONCILESTATUS = 0 WHERE Z_PK = 102;
    \\-- A transfer marked on the split, the way current Quicken files do it;
    \\-- 103 is marked by its target account.
    \\UPDATE ZCASHFLOWTRANSACTIONENTRY SET ZTRANSFER = '1004' WHERE Z_PK = 1011;
    \\
    \\-- Renaming rules turn the name a bank sends into a payee. As in real
    \\-- files, a rule holds only the name its type matches and '' for the
    \\-- other. Rule 2 has never been used, and rule 3 has a type no real file
    \\-- has shown.
    \\CREATE TABLE ZRENAMINGRULE (Z_PK INTEGER PRIMARY KEY, ZRULETYPE INTEGER, ZRULEPATTERN VARCHAR,
    \\  ZTARGETPAYEENAME VARCHAR, ZORIGINALSTATEMENTNAME VARCHAR, ZORIGINALQUICKENNAME VARCHAR,
    \\  ZRULELASTUSEDDATE TIMESTAMP, ZCREATIONTIMESTAMP TIMESTAMP);
    \\INSERT INTO ZRENAMINGRULE VALUES
    \\  (1, 1, 'Wholefds Mkt', 'Whole Foods', '', 'Wholefds Mkt', 728352000, 723427200),
    \\  (2, 2, 'SQ *CAFE LUNA', 'Café Luna', 'SQ *CAFE LUNA 0042', '', NULL, 723859200),
    \\  (3, 7, 'ZETA PARK', 'Zeta Parking', 'ZETA PARK 88', 'Zeta Park', NULL, 723859200);
    \\
    \\-- QuickFill rules memorise what a payee's transaction looks like. Quicken
    \\-- stores "no amount" as 0. Whole Foods has two rules; rule 71 has two
    \\-- splits and rule 72 is a transfer.
    \\CREATE TABLE ZQUICKFILLRULE (Z_PK INTEGER PRIMARY KEY, ZPAYEENAME VARCHAR, ZAMOUNT DECIMAL,
    \\  ZLASTUSEDTIMESTAMP TIMESTAMP, ZUSEFORDOWNLOADEDTRANSACTIONS INTEGER,
    \\  ZISNOTEDITABLEBYTRANSACTIONS INTEGER);
    \\INSERT INTO ZQUICKFILLRULE VALUES
    \\  (70, 'Whole Foods', 0, 728438400, 1, 0),
    \\  (71, 'Whole Foods', -100.0, 726969600, 0, 1),
    \\  (72, 'Transfer to Savings', -500.0, 727401600, 0, 0),
    \\  (73, 'ACME Corp', 3000.0, 726969600, 0, 0),
    \\  (74, 'Card Services', NULL, NULL, NULL, NULL),
    \\  (75, 'Whole Foods', 0, 728438400, 0, 0);
    \\CREATE TABLE ZQUICKFILLRULESPLITENTRY (Z_PK INTEGER PRIMARY KEY, ZQUICKFILLRULE INTEGER,
    \\  ZSEQUENCENUMBER INTEGER, ZCATEGORYTAG INTEGER, ZTRANSFERACCOUNT INTEGER, ZAMOUNT DECIMAL,
    \\  ZMEMO VARCHAR);
    \\INSERT INTO ZQUICKFILLRULESPLITENTRY VALUES
    \\  (700, 70, 1, 11, NULL, 0, NULL),
    \\  -- Stored out of order: the sequence number decides.
    \\  (701, 71, 2, 12, NULL, -20.0, 'coffee beans'),
    \\  (702, 71, 1, 20, NULL, -80.0, ''),
    \\  (703, 72, 1, NULL, 3, -500.0, NULL),
    \\  (704, 73, 1, 13, NULL, 3000.0, NULL),
    \\  (705, 74, 1, NULL, NULL, 0, NULL),
    \\  -- A split left behind by a rule that no longer exists.
    \\  (706, NULL, 1, 11, NULL, 0, NULL);
    \\-- A payee merged away or deleted keeps its row too, with a raised count.
    \\-- Payee 25 has no count at all.
    \\ALTER TABLE ZUSERPAYEE ADD COLUMN ZDELETIONCOUNT INTEGER;
    \\UPDATE ZUSERPAYEE SET ZDELETIONCOUNT = 0 WHERE Z_PK BETWEEN 20 AND 24;
    \\UPDATE ZUSERPAYEE SET ZDELETIONCOUNT = 2 WHERE Z_PK = 26;
    \\-- Deleting a rule in Quicken keeps its row: the deletion count goes to 1
    \\-- and its splits are detached. Rule 75 was deleted; rule 74 has no count.
    \\ALTER TABLE ZQUICKFILLRULE ADD COLUMN ZDELETIONCOUNT INTEGER;
    \\UPDATE ZQUICKFILLRULE SET ZDELETIONCOUNT = 0 WHERE Z_PK BETWEEN 70 AND 73;
    \\UPDATE ZQUICKFILLRULE SET ZDELETIONCOUNT = 1 WHERE Z_PK = 75;
    \\
    \\-- Budgets: one target per line item and month (YYYYMM). Spending targets
    \\-- are positive and income targets negative. A parent's target covers its
    \\-- subcategories and stands even when they add up to more: in February
    \\-- Food & Dining says 50 while its subcategories add up to 110.
    \\CREATE TABLE ZBUDGET (Z_PK INTEGER PRIMARY KEY, ZDELETIONCOUNT INTEGER, ZCURRENCY VARCHAR, ZNAME VARCHAR);
    \\INSERT INTO ZBUDGET VALUES (80, 0, 'USD', '2023 Budget'), (81, NULL, 'USD', '2024 Budget'),
    \\  (82, 1, 'USD', 'Deleted Budget');
    \\CREATE TABLE ZBUDGETLINEITEM (Z_PK INTEGER PRIMARY KEY, ZDELETIONCOUNT INTEGER, ZBUDGET INTEGER, ZCATEGORYTAG INTEGER);
    \\INSERT INTO ZBUDGETLINEITEM VALUES
    \\  -- 2023 has no line for Groceries, which sits between these two.
    \\  (800, 0, 80, 10), (801, 0, 80, 20),
    \\  (810, 0, 81, 10), (811, 0, 81, 11), (812, 0, 81, 12), (813, 0, 81, 13), (814, 0, 81, 18),
    \\  (815, NULL, 81, 21), (816, 1, 81, 18), (820, 0, 82, 10);
    \\CREATE TABLE ZBUDGETTARGET (Z_PK INTEGER PRIMARY KEY, ZDELETIONCOUNT INTEGER, ZLINEITEM INTEGER,
    \\  ZEFFECTIVEDATENUM INTEGER, ZAMOUNT DECIMAL);
    \\INSERT INTO ZBUDGETTARGET VALUES
    \\  (8000, 0, 800, 202312, 15), (8001, 0, 801, 202312, 20),
    \\  (8100, 0, 810, 202401, 300), (8101, 0, 811, 202401, 150), (8102, 0, 812, 202401, 40),
    \\  (8103, 0, 813, 202401, -3000), (8104, 0, 814, 202401, 25), (8105, NULL, 815, 202401, 10),
    \\  (8110, 0, 810, 202402, 50), (8111, 0, 811, 202402, 70), (8112, 0, 812, 202402, 40),
    \\  -- Left behind: a deleted target, one on a deleted line, one with no line.
    \\  (8120, 1, 811, 202401, 9999), (8121, 0, 816, 202401, 9999), (8122, 1, NULL, 202401, 9999),
    \\  (8200, 0, 820, 202403, 9999);
    \\-- Quicken's budget window counts the accounts that are used in reports.
    \\ALTER TABLE ZACCOUNT ADD COLUMN ZUSEDINREPORTS INTEGER;
    \\UPDATE ZACCOUNT SET ZUSEDINREPORTS = 1;
    \\ALTER TABLE ZACCOUNT ADD COLUMN ZSIMPLEINVESTING INTEGER;
    \\UPDATE ZACCOUNT SET ZSIMPLEINVESTING = 0;
    \\-- What each trade did to a lot: its units and cost before and after.
    \\ALTER TABLE ZTRANSACTION ADD COLUMN ZUNITS DECIMAL;
    \\CREATE TABLE ZLOTMOD (Z_PK INTEGER PRIMARY KEY, ZLOT INTEGER, ZTRANSACTION INTEGER, ZDELETIONCOUNT INTEGER,
    \\  ZBEFOREUNITS DECIMAL, ZAFTERUNITS DECIMAL, ZBEFORECOSTBASIS DECIMAL, ZAFTERCOSTBASIS DECIMAL);
    \\-- A transaction's own amount is the sum of its splits.
    \\ALTER TABLE ZTRANSACTION ADD COLUMN ZAMOUNT DECIMAL;
    \\UPDATE ZTRANSACTION SET ZAMOUNT =
    \\  (SELECT SUM(s.ZAMOUNT) FROM ZCASHFLOWTRANSACTIONENTRY s WHERE s.ZPARENT = ZTRANSACTION.Z_PK);
;

/// What `<bundle>/data` holds while Quicken is closed: Core Data metadata
/// only, no ZACCOUNT.
pub const locked_stub_sql =
    \\CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
    \\CREATE TABLE Z_METADATA (Z_VERSION INTEGER PRIMARY KEY, Z_UUID VARCHAR(255), Z_PLIST BLOB);
;

pub const Kind = enum { unlocked, locked_stub };

/// Spaces and an apostrophe, like real Quicken file names.
pub const bundle_name = "Pat's Test Finances.quicken";

/// A `<bundle_name>/data` bundle in a temporary directory.
pub const TempBundle = struct {
    tmp: std.testing.TmpDir,
    /// Absolute path of the bundle directory.
    bundle_path: [:0]const u8,
    /// Absolute path of its `data` file.
    data_path: [:0]const u8,

    pub fn create(gpa: std.mem.Allocator, kind: Kind) !TempBundle {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        try tmp.dir.createDir(std.testing.io, bundle_name, .default_dir);

        var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
        const dir_len = try tmp.dir.realPath(std.testing.io, &dir_buf);
        const bundle_path = try std.fs.path.joinZ(gpa, &.{ dir_buf[0..dir_len], bundle_name });
        errdefer gpa.free(bundle_path);
        const data_path = try std.fs.path.joinZ(gpa, &.{ bundle_path, "data" });
        errdefer gpa.free(data_path);

        try write(data_path, kind);
        return .{ .tmp = tmp, .bundle_path = bundle_path, .data_path = data_path };
    }

    /// Replaces `data` with a new file, as Quicken does when it opens or
    /// closes a document. The new file has a new inode.
    pub fn replace(b: *TempBundle, kind: Kind) !void {
        try b.tmp.dir.deleteFile(std.testing.io, bundle_name ++ "/data");
        try write(b.data_path, kind);
    }

    pub fn deinit(b: *TempBundle, gpa: std.mem.Allocator) void {
        gpa.free(b.data_path);
        gpa.free(b.bundle_path);
        b.tmp.cleanup();
    }

    fn write(path: [:0]const u8, kind: Kind) !void {
        const db = try sqlite.Db.open(path, .read_write_create);
        defer db.close();
        try db.exec(switch (kind) {
            .unlocked => unlocked_sql,
            .locked_stub => locked_stub_sql,
        });
    }
};

test "fixture builds both shapes" {
    var unlocked = try TempBundle.create(std.testing.allocator, .unlocked);
    defer unlocked.deinit(std.testing.allocator);
    const db = try sqlite.Db.open(unlocked.data_path, .read_only);
    defer db.close();
    try std.testing.expectEqual(@as(?i64, 18), try db.queryInt("SELECT count(*) FROM ZCASHFLOWTRANSACTIONENTRY", &.{}));

    var stub = try TempBundle.create(std.testing.allocator, .locked_stub);
    defer stub.deinit(std.testing.allocator);
}
