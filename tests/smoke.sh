#!/usr/bin/env bash
set -euo pipefail

echo "== identity =="
id
test "$(id -u)" = "1000"

echo "== versions =="
pdflatex --version | head -1
latexmk --version | head -1
biber --version
uv --version
python3 --version
git --version
gh --version | head -1
pandoc --version | head -1
gcc --version | head -1
gfortran --version | head -1
pi --version
opencode --version

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

echo "== latex: biblatex + biber =="
cat > sample.tex <<'EOF'
\documentclass{article}
\usepackage{amsmath,graphicx,geometry,hyperref,booktabs,xcolor}
\usepackage[backend=biber,style=numeric]{biblatex}
\addbibresource{refs.bib}
\begin{document}
Hello \cite{knuth1984}.
\begin{equation} E = mc^2 \end{equation}
\printbibliography
\end{document}
EOF
cat > refs.bib <<'EOF'
@book{knuth1984, author={Knuth, Donald E.}, title={The TeXbook}, year={1984}, publisher={Addison-Wesley}}
EOF
latexmk -pdf -interaction=nonstopmode -halt-on-error sample.tex >/dev/null
test -s sample.pdf
pdfinfo sample.pdf | grep -q '^Pages:'

echo "== uv + python =="
uv run python -c "import sys; print(sys.version)"

echo "== build toolchain =="
printf '#include <stdio.h>\nint main(void){puts("c-ok");return 0;}\n' > hello.c
gcc -o hello_c hello.c && ./hello_c | grep -q c-ok
printf 'program h\nprint *, "fortran-ok"\nend program h\n' > hello.f90
gfortran -o hello_f hello.f90 && ./hello_f | grep -q fortran-ok

echo "== pandoc / poppler =="
printf '# Title\n\nText.\n' | pandoc -f markdown -t latex >/dev/null
pdftotext sample.pdf - | grep -q Knuth

echo "SMOKE PASS"
