" Does each lesson with the keys its text teaches, then runs :Check.
" Run by tests/vimrc.bats as: vim -es -u home/vimrc -S this-file
" Writes what :Check said to $VIM_TEST_OUT, one line for each day.

let s:out = []

" Puts the cursor in the try part of exercise n, on the first match of pattern.
function! s:Go(n, pattern) abort
  call cursor(1, 1)
  call search('^--- ' . a:n)
  call cursor(line('.') + 1, 1)
  if a:pattern !=# ''
    call search(a:pattern, 'c')
  endif
endfunction

function! s:Do(day, steps) abort
  execute 'Practice' a:day
  let l:before = execute('Check')
  for [l:n, l:pattern, l:keys] in a:steps
    call s:Go(l:n, l:pattern)
    call feedkeys(l:keys, 'xt')
  endfor
  call add(s:out, a:day . '|' . trim(l:before) . '|' . trim(execute('Check')))
endfunction

call s:Do(1, [[1, 't sat', 'x'], [2, 'f', "idef \<Esc>"], [3, 'run', 'x'], [3, 'n res', "ir\<Esc>"], [3, 'lt', "iu\<Esc>"]])
call s:Do(2, [[1, '', "A:\<Esc>"], [2, '', "I# \<Esc>"], [3, '', "wwwwwwcwblue\<Esc>"], [4, '', '$x']])
call s:Do(3, [[1, 'very', 'dw'], [2, 'remove', 'dd'], [3, 'x', "cwtotal\<Esc>"], [4, ' #', 'D']])
call s:Do(4, [[1, '', 'yyp'], [2, '', 'ddp'], [3, 'old', '3dd']])
call s:Do(5, [[1, 'write', "ci\"Ada\<Esc>"], [2, 'first', "ci(a, b\<Esc>"], [3, 'tmp', "ciwuser\<Esc>"], [3, 'tmp', '.'], [3, 'tmp', '.']])
call s:Do(6, [[1, '', "/mistke\<CR>cwmistake\<Esc>"], [2, '', ":s/cat/dog/g\<CR>"], [3, '', "Vj:s/get/fetch/g\<CR>"]])
call s:Do(7, [[1, 'print', '>>'], [2, '', "ofor price in prices:\<Esc>"], [3, 'nam)', "ciwname\<Esc>"], [3, '# old', 'dd'], [3, 'messge', "ciwmessage\<Esc>"], [3, '"name"', 'x$x'], [3, 'return', '>>']])

" A changed marker line and a :Check outside a lesson say what to do.
Practice 1
call s:Go(1, '')
normal! kdd
call add(s:out, 'marker|' . trim(execute('Check')))
enew
call add(s:out, 'outside|' . trim(execute('Check')))
Practice 9
call add(s:out, 'day9|' . trim(execute('Practice 9')))
Practice
call add(s:out, 'next|' . getline(1))
Keys
call add(s:out, 'keys|' . getline(1))

call writefile(s:out, $VIM_TEST_OUT)
qall!
