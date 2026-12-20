import zipfile, re

SRC = r"C:\Users\ADMIN\Downloads\VORA DATA VIJAYBHAI - WITH CORRELATION.xlsx"
z = zipfile.ZipFile(SRC)
wb = z.read("xl/workbook.xml").decode('utf-8')
sheet_tags = re.findall(r'<sheet name="([^"]*)"[^/]*r:id="(rId\d+)"/>', wb)
rels = z.read("xl/_rels/workbook.xml.rels").decode('utf-8')
rel_map = dict(re.findall(r'<Relationship Id="(rId\d+)"[^>]*Target="worksheets/(sheet\d+\.xml)"', rels))
name_to_file = {name: rel_map[rid] for name, rid in sheet_tags if rid in rel_map}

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

for sheetname in ["DHRANGADHRA RENUMBERED","ZINZUWADA RENUMBERED"]:
    sheetfile = name_to_file[sheetname]
    rows = get_rows(sheetfile)
    total = len(rows) - 1
    skipped = 0
    for rn, rowvals in rows[1:]:
        c = row_to_dict(rowvals, 50)
        member_name = c[2]
        family_code = c[44]
        if not family_code.strip() or not member_name.strip():
            skipped += 1
            if skipped <= 10:
                print(sheetname, "row", rn, "MEMBER=", repr(c[2]), "CODE=", repr(c[44]), "RAW A-F:", c[0:6])
    print(sheetname, "total:", total, " skipped:", skipped)
