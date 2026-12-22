# Finish md-pdf. Edit ONLY pdf/. Read haiku-common.md too. Your earlier uncommitted work is in the tree.
1. `make run [FILE=x]` becomes: `$(AEROGEL) app --dir dist --port $(PORT) [--file "$(FILE)"]` (aerogel/docs/web_app.md;
   keep the replace-the-installed-app warning when FILE is set). Delete scripts/md_pdf_run.py and pdf/.tmp.
2. Replace scripts/build_dist.py with POSIX sh/Makefile (keep the marker/CSP checks; compare dist/ to the old output).
3. User report: "md-pdf shows no ui after opening a pdf, cant close the app". Reproduce (headless, temp HOME, screenshot),
   including a second open after reinstall and a PDF with spaces; fix the cause or say you could not reproduce.
4. ~/Downloads is refused by showDirectoryPicker: add a fallback `<input type=file webkitdirectory>` "Browse folder
   (read-only)" on the start page.
5. Get the e2e suite green (handle the beforeunload dialog; free port only). Update README.
Do not commit; report what changed and what you did not verify.
