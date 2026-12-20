import zipfile, re, os, json
from datetime import datetime

SRC = r"C:\Users\ADMIN\Downloads\VORA DATA VIJAYBHAI - WITH CORRELATION.xlsx"
OUT = r"C:\Users\ADMIN\VORA-PARIVAR\scripts\import_members.sql"

z = zipfile.ZipFile(SRC)
wb = z.read("xl/workbook.xml").decode('utf-8')
sheet_tags = re.findall(r'<sheet name="([^"]*)"[^/]*r:id="(rId\d+)"/>', wb)
rels = z.read("xl/_rels/workbook.xml.rels").decode('utf-8')
rel_map = dict(re.findall(r'<Relationship Id="(rId\d+)"[^>]*Target="worksheets/(sheet\d+\.xml)"', rels))
name_to_file = {name: rel_map[rid] for name, rid in sheet_tags if rid in rel_map}
print("sheets found:", name_to_file)

def get_rows(sheetfile):
    data = z.read("xl/worksheets/"+sheetfile).decode('utf-8', errors='ignore')
    rows = re.findall(r'<row r="(\d+)">(.*?)</row>', data, re.S)
    out = []
    for rn, content in rows:
        cells = re.findall(r'<c r="([A-Z]+)(\d+)"[^>]*>(?:<is><t[^>]*>(.*?)</t></is>)?</c>', content, re.S)
        rowvals = {}
        for col, _rn, text in cells:
            rowvals[col] = text
        out.append((int(rn), rowvals))
    return out

def colnum(letters):
    n = 0
    for ch in letters:
        n = n*26 + (ord(ch)-64)
    return n

def esc(s):
    if s is None: return 'null'
    s = str(s).replace("'", "''")
    return "'" + s + "'"

def esc_or_null(s, maxlen=None):
    if s is None or s.strip()=='':
        return 'null'
    if maxlen: s = s[:maxlen]
    return esc(s.strip())

def parse_date(s):
    if not s or not s.strip(): return 'null'
    m = re.match(r'(\d{2})-(\d{2})-(\d{4})', s.strip())
    if not m: return 'null'
    d,mo,y = m.groups()
    try:
        datetime(int(y),int(mo),int(d))
    except ValueError:
        return 'null'
    if int(y) < 1850:
        # near-zero Excel serial artifact (e.g. "06-05-1900"), not a real birthdate
        return 'null'
    return esc(f'{y}-{mo}-{d}')

def row_to_dict(rowvals, ncols=50):
    out = []
    for i in range(1, ncols+1):
        letters = ''
        n = i
        while n > 0:
            n, r = divmod(n-1, 26)
            letters = chr(65+r) + letters
        out.append(rowvals.get(letters, ''))
    return out

inserts = []
for sheetname, branch in [("DHRANGADHRA RENUMBERED","dhrangadhra"), ("ZINZUWADA RENUMBERED","zinzuwada")]:
    sheetfile = name_to_file[sheetname]
    rows = get_rows(sheetfile)
    count = 0
    for rn, rowvals in rows[1:]:
        c = row_to_dict(rowvals, 50)
        # indices (0-based) per HEADERS layout documented in the build scripts
        original_family_no = c[0]
        member_name = c[2]
        dob_raw = c[3]
        mob = c[5]
        gender = c[6]
        city = c[8]
        pincode = c[17]
        state = c[18]
        mob1 = c[21]
        education = c[46]
        occupation_status = c[47]
        business_type = c[48]
        company_name = c[49]
        father = c[29]
        ancestors = [c[i] for i in range(30,42)]
        generation = c[43]
        family_code = c[44]
        relation = c[45]

        if not member_name.strip():
            print("  SKIPPED (no name at all):", sheetname, rn, c[0:6])
            continue

        fc = family_code.strip()
        if not fc:
            # relationship couldn't be auto-classified earlier; fall back to the
            # original household number so the person is still imported and
            # searchable, just flagged for manual review via relation text.
            m = re.search(r'(\d+)', original_family_no or '')
            prefix = 'D' if branch=='dhrangadhra' else 'Z'
            fc = prefix + (m.group(1) if m else '0') + '-UNRESOLVED'
            if not relation.strip():
                relation = 'UNRESOLVED - needs manual review'

        mobile_onfile = mob.strip() if mob.strip() else mob1.strip()
        lineage_list = [a for a in ([father]+ancestors) if a and a.strip()]
        lineage_json = json.dumps(lineage_list, ensure_ascii=False)

        gen_val = generation.strip()
        gen_sql = gen_val if gen_val.isdigit() else 'null'

        inserts.append(
            "(" + ",".join([
                esc_or_null(original_family_no),
                esc(branch),
                esc(member_name.strip()),
                esc_or_null(relation),
                gen_sql,
                esc_or_null(gender),
                parse_date(dob_raw),
                esc_or_null(city),
                esc_or_null(state),
                esc_or_null(pincode),
                esc_or_null(mobile_onfile),
                esc_or_null(education),
                esc_or_null(occupation_status),
                esc_or_null(business_type),
                esc_or_null(company_name),
                esc(fc),
                "'"+lineage_json.replace("'", "''")+"'::jsonb",
            ]) + ")"
        )
        count += 1
    print(sheetname, "-> rows prepared:", count)

with open(OUT, "w", encoding="utf-8") as f:
    f.write("truncate table public.vp_members restart identity cascade;\n")
    f.write("insert into public.vp_members\n")
    f.write("(original_family_no, branch, name, relation, generation, gender, dob, city, state, pincode, mobile_onfile, education, occupation_status, business_type, company_name, family_code, lineage)\nvalues\n")
    f.write(",\n".join(inserts))
    f.write(";\n")

print("total rows:", len(inserts))
print("wrote", OUT)
