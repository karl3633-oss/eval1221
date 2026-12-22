# TRD: 수행평가 제출 현황판

| 항목 | 내용 |
|---|---|
| 문서 종류 | 기술 요구사항 정의서 (Technical Requirements Document) |
| 관련 문서 | [PRD.md](PRD.md), [README.md](README.md) |
| 작성일 | 2026-12-21 |
| 상태 | 초안 (v0.1) |

---

## 1. 전체 구조

```
 학생 브라우저 ──(publishable 키, 비로그인 anon)──┐
                                                  ├──> Supabase
 교사 브라우저 ──(이메일 로그인, authenticated)───┘     ├─ PostgreSQL (테이블 + RLS)
                                                        ├─ Auth (교사 계정 1개)
        index.html (정적 파일 1개)                      ├─ Storage (submissions 버킷, 비공개)
        - ?teacher 없으면 학생 화면                     └─ Realtime (submissions 변경 알림)
        - ?teacher 있으면 교사 화면
```

- **프론트엔드**: `index.html` 한 파일. HTML + CSS + 순수 JavaScript. 빌드 도구 없음.
- **라이브러리**: `@supabase/supabase-js` v2 (CDN `https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2`)
- **백엔드**: Supabase. 권한은 DB 정책과 DB 함수로 처리. AI 채점만 Edge Function `grade`(`supabase/functions/grade/index.ts`)가 Gemini API를 부름
- **호스팅**: 정적 호스팅 아무 곳 (GitHub Pages, Netlify Drop, Vercel 등)

### 1.1 두 가지 실행 모드
| 모드 | 조건 | 데이터 저장 | 용도 |
|---|---|---|---|
| 데모 | `index.html` 상단 `CONFIG`의 URL·키가 비어 있음 | 브라우저 `localStorage` | Supabase 연결 전 화면 미리보기 |
| 실제 | `CONFIG`에 Supabase URL·publishable 키 입력 | Supabase | 실제 운영 |

두 모드는 같은 화면 코드를 쓰고, 데이터 접근 계층(`DataStore`)만 바뀐다.

## 2. 데이터 모델

```
teachers (교사 등록)
classes      1 ──< submissions
assessments  1 ──< submissions
```

### 2.1 `teachers`
| 컬럼 | 타입 | 설명 |
|---|---|---|
| user_id | uuid PK, FK → auth.users | 교사 계정 |
| created_at | timestamptz | |

### 2.2 `classes` — 학년도별 반 구성
| 컬럼 | 타입 | 설명 |
|---|---|---|
| id | bigint PK | |
| year | int | 학년도 (예: 2027) |
| school | text | 학교 이름 (겸임 학교 구분, 예: `한빛중학교`) |
| grade | int | 학년 (1~3) |
| name | text | 반 이름 (예: `1반`) |
| student_count | int | 인원 (번호 선택 범위) |
| sort_order | int | 표시 순서 |

### 2.3 `assessments` — 수행평가
| 컬럼 | 타입 | 설명 |
|---|---|---|
| id | bigint PK | |
| year | int | 학년도 |
| semester | int | 1 또는 2 |
| school | text, null 허용 | 대상 학교. 비어 있으면 모든 학교 대상 |
| title | text | 제목 |
| description | text | 안내문 |
| due_at | timestamptz, null 허용 | 마감 일시 (지나면 `지각`) |
| submit_type | text | 파일·링크 받기: `file` / `link` / `both`(둘 중 하나 이상) / `none`(받지 않음) |
| questions | jsonb | 글 작성 양식. `[{ "q": 문항, "guide": 쓰는 요령, "template": 글 틀, "min": 최소 글자 수 }]` (예전 형식 `["문항"]`도 읽음). 비어 있으면 글을 받지 않음 (최대 10문항) |
| criteria | jsonb | 채점 기준. `[{ "name": 평가요소, "items": [{ "text": 세부 항목, "points": 배점 }] }]`. 있으면 AI가 세부 항목마다 충족 여부를 판단해 더함 |
| rubric | text | AI에게 덧붙일 채점 원칙. criteria 가 비어 있는 예전 수행평가에서는 평가 기준 자체로 쓰임. 열린 수행평가는 학생(anon)도 API로 읽을 수 있으므로 비밀 내용을 적지 않는다 |
| max_score | numeric(6,1), null 허용 | 만점. criteria 가 있으면 세부 항목 배점 합계로 자동 저장. 문항과 만점이 있어야 채점 기능이 켜짐 |
| is_open | boolean | 제출 받는 중인지 |
| sort_order | int | 표시 순서 |

### 2.4 `submissions` — 제출 (덮어쓰지 않고 쌓음)
| 컬럼 | 타입 | 설명 |
|---|---|---|
| id | bigint PK | |
| assessment_id | bigint FK (cascade 삭제) | |
| class_id | bigint FK (cascade 삭제) | |
| student_no | int | 번호 |
| student_name | text | 이름 |
| link_url | text | 제출 링크 |
| memo | text | 학생 메모 |
| file_path | text | Storage 경로 `{assessment_id}/{uuid}.{확장자}` (한글 파일명 문제를 피하려고 원래 이름은 file_name에 따로 저장) |
| file_name | text | 원래 파일 이름 |
| file_size | bigint | 바이트 |
| answers | jsonb | 글 작성 답 `[{ "q": 문항, "a": 답 }]` (문항당 5000자 이하) |
| writing_log | jsonb | 문항별 작성 기록: 붙여넣기 목록(최대 30개, 각 500자까지 보관), 붙여넣은 글자 수, 작성 시간, 최종 글자 수 |
| submitted_at | timestamptz | 서버 시각 |
| feedback | text, 200자 이하 | 교사 피드백 한 줄 (교사만 보고 씀) |
| feedback_at | timestamptz | 피드백을 남긴 시각 |
| score | numeric | 교사가 확정한 점수 |
| ai_score | numeric | Gemini가 제안한 점수 (확정 전 참고용) |
| ai_feedback | text, 2000자 이하 | 학생에게 줄 피드백. AI가 초안을 쓰고 교사가 고침 |
| ai_detail | jsonb | `{ criteria: [{ name, score, max, reason }], model }` |
| ai_at | timestamptz | AI 채점 시각 |

**현황판 규칙**: 학생(반+번호)·수행평가별로 **가장 최근 제출**을 기준으로 표시한다.
`submitted_at > due_at` 이면 `지각 제출`, 제출이 없으면 `미제출`.

## 3. 권한 설계 (RLS)

| 대상 | 학생 (anon) | 교사 (teachers에 등록된 계정) | 그 외 로그인 계정 |
|---|---|---|---|
| classes | 읽기 | 전체 | 읽기 |
| assessments | **열림만** 읽기 | 전체 | 열림만 읽기 |
| submissions | ❌ (함수로만 제출) | 읽기·삭제·피드백·점수 칸 수정 | ❌ |
| Storage 업로드 | 열린 수행평가 폴더에만 | 전체 | 열린 수행평가 폴더에만 |
| Storage 읽기 | ❌ | 읽기·삭제 | ❌ |

- 학생 제출은 `submit_assessment()` 함수(SECURITY DEFINER)로만 한다. 함수가 열림 여부, 반, 번호 범위, 제출 방식을 검사한다.
- 교사 등록: 교사가 계정을 만든 뒤 처음 로그인하면 `claim_teacher()`가 **teachers가 비어 있을 때만** 그 계정을 교사로 등록한다. 이후 가입한 계정은 교사가 될 수 없다.
- 운영 시작 후에는 Supabase 대시보드에서 **신규 가입(Sign ups)을 끈다.**

## 4. SQL (마이그레이션)

Supabase SQL Editor에서 그대로 실행하거나, 마이그레이션으로 적용한다. 같은 내용이 [supabase/setup.sql](supabase/setup.sql)에 파일로 있다.

```sql
-- ========== 테이블 ==========
create table public.teachers (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table public.classes (
  id bigint generated always as identity primary key,
  year int not null,
  school text not null default '',
  grade int not null check (grade between 1 and 3),
  name text not null,
  student_count int not null check (student_count between 1 and 60),
  sort_order int not null default 0,
  unique (year, school, grade, name)
);

create table public.assessments (
  id bigint generated always as identity primary key,
  year int not null,
  semester int not null check (semester in (1, 2)),
  school text,  -- null 이면 모든 학교 대상
  title text not null,
  description text not null default '',
  due_at timestamptz,
  submit_type text not null default 'both' check (submit_type in ('file', 'link', 'both', 'none')),
  questions jsonb not null default '[]'::jsonb check (jsonb_typeof(questions) = 'array'),  -- 글 작성 양식
  criteria jsonb not null default '[]'::jsonb check (jsonb_typeof(criteria) = 'array'), -- 채점 기준: 평가요소 > 세부 항목(배점)
  rubric text not null default '',                              -- AI에게 덧붙일 채점 원칙
  max_score numeric(6,1) check (max_score between 1 and 1000),  -- 만점. null 이면 점수 안 매김
  is_open boolean not null default false,
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

create table public.submissions (
  id bigint generated always as identity primary key,
  assessment_id bigint not null references public.assessments(id) on delete cascade,
  class_id bigint not null references public.classes(id) on delete cascade,
  student_no int not null,
  student_name text not null,
  link_url text,
  memo text,
  file_path text,
  file_name text,
  file_size bigint,
  answers jsonb,      -- [{ "q": "문항", "a": "답" }, ...]
  writing_log jsonb,  -- 문항별 { pastes, pasted_chars, active_ms, started_at, final_len }
  submitted_at timestamptz not null default now(),
  feedback text check (char_length(feedback) <= 200),  -- 교사 피드백 한 줄
  feedback_at timestamptz,
  score numeric(6,1),                                     -- 교사가 확정한 점수
  ai_score numeric(6,1),                                  -- AI 제안 점수
  ai_feedback text check (char_length(ai_feedback) <= 2000),  -- 학생에게 줄 피드백 (AI 초안, 교사가 고침)
  ai_detail jsonb,                                        -- 기준별 점수와 이유
  ai_at timestamptz
);

create index on public.classes (year);
create index on public.assessments (year, semester);
create index on public.submissions (assessment_id);
create index on public.submissions (class_id, student_no);

-- ========== 교사 판별 함수 ==========
create or replace function public.is_teacher()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.teachers where user_id = auth.uid());
$$;

create or replace function public.claim_teacher()
returns boolean
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null then
    return false;
  end if;
  if not exists (select 1 from public.teachers) then
    insert into public.teachers (user_id) values (auth.uid());
  end if;
  return exists (select 1 from public.teachers where user_id = auth.uid());
end;
$$;

-- ========== 학생 제출 함수 ==========
create or replace function public.submit_assessment(
  p_assessment_id bigint,
  p_class_id bigint,
  p_student_no int,
  p_student_name text,
  p_link_url text default null,
  p_memo text default null,
  p_file_path text default null,
  p_file_name text default null,
  p_file_size bigint default null,
  p_answers jsonb default null,      -- [{ "a": "답" }, ...] 문항 순서대로
  p_writing_log jsonb default null   -- 문항별 붙여넣기·작성 시간 기록
)
returns table (id bigint, submitted_at timestamptz)
language plpgsql security definer set search_path = ''
as $$
declare
  a public.assessments;
  c public.classes;
  qn int;
  v_answers jsonb;
begin
  select * into a from public.assessments where assessments.id = p_assessment_id;
  if a.id is null or not a.is_open then
    raise exception '지금은 제출할 수 없는 수행평가입니다.';
  end if;

  select * into c from public.classes where classes.id = p_class_id;
  if c.id is null or c.year <> a.year then
    raise exception '반 정보가 올바르지 않습니다.';
  end if;
  if a.school is not null and a.school <> c.school then
    raise exception '이 수행평가는 다른 학교 대상입니다.';
  end if;
  if p_student_no < 1 or p_student_no > c.student_count then
    raise exception '번호가 올바르지 않습니다.';
  end if;
  if coalesce(trim(p_student_name), '') = '' or length(p_student_name) > 20 then
    raise exception '이름을 확인해 주세요.';
  end if;

  if a.submit_type = 'file' and p_file_path is null then
    raise exception '파일을 첨부해 주세요.';
  end if;
  if a.submit_type = 'link' and coalesce(trim(p_link_url), '') = '' then
    raise exception '링크를 입력해 주세요.';
  end if;
  if a.submit_type = 'both' and p_file_path is null and coalesce(trim(p_link_url), '') = '' then
    raise exception '파일이나 링크 중 하나는 제출해 주세요.';
  end if;
  if p_file_path is not null and split_part(p_file_path, '/', 1) <> a.id::text then
    raise exception '파일 경로가 올바르지 않습니다.';
  end if;
  if p_link_url is not null and p_link_url <> '' and p_link_url !~* '^https?://' then
    raise exception '링크는 http:// 또는 https:// 로 시작해야 합니다.';
  end if;
  if a.submit_type = 'none' then  -- 파일·링크를 받지 않는 수행평가
    p_file_path := null; p_file_name := null; p_file_size := null; p_link_url := null;
  end if;

  -- 글 작성 문항: 모든 문항에 답이 있어야 함. 문항 글은 서버의 것을 그대로 붙여 저장
  -- 문항은 { q, guide, template, min } 객체 (예전 형식인 문자열도 허용)
  qn := jsonb_array_length(a.questions);
  if qn > 0 then
    if p_answers is null or jsonb_typeof(p_answers) <> 'array' or jsonb_array_length(p_answers) <> qn then
      raise exception '모든 문항에 답을 써 주세요.';
    end if;
    if exists (
      select 1
      from jsonb_array_elements(a.questions) with ordinality as q(v, n)
      cross join lateral (select
          coalesce(p_answers -> ((q.n - 1)::int) ->> 'a', '') as raw,
          btrim(coalesce(p_answers -> ((q.n - 1)::int) ->> 'a', ''), E' \t\r\n') as ans,
          btrim(case when jsonb_typeof(q.v) = 'object' then coalesce(q.v ->> 'template', '') else '' end, E' \t\r\n') as tpl,
          case when jsonb_typeof(q.v) = 'object' then coalesce((q.v ->> 'min')::int, 0) else 0 end as min_len) x
      where x.ans = '' or x.ans = x.tpl or char_length(x.raw) > 5000
         or char_length(x.ans) - char_length(x.tpl) < x.min_len
    ) then
      raise exception '모든 문항에 답을 써 주세요. 정해진 최소 글자 수를 지키고 5000자를 넘지 않아야 합니다.';
    end if;
    if p_writing_log is not null and (jsonb_typeof(p_writing_log) <> 'array' or octet_length(p_writing_log::text) > 200000) then
      raise exception '작성 기록이 올바르지 않습니다.';
    end if;
    select jsonb_agg(jsonb_build_object(
             'q', case when jsonb_typeof(q.v) = 'string' then q.v #>> '{}' else q.v ->> 'q' end,
             'a', p_answers -> ((q.n - 1)::int) ->> 'a') order by q.n)
      into v_answers
      from jsonb_array_elements(a.questions) with ordinality as q(v, n);
  end if;

  return query
  insert into public.submissions
    (assessment_id, class_id, student_no, student_name, link_url, memo, file_path, file_name, file_size, answers, writing_log)
  values
    (a.id, c.id, p_student_no, trim(p_student_name),
     nullif(trim(p_link_url), ''), left(nullif(trim(p_memo), ''), 500),
     p_file_path, p_file_name, p_file_size,
     v_answers, case when qn > 0 then p_writing_log end)
  returning submissions.id, submissions.submitted_at;
end;
$$;

-- 함수 실행 권한
revoke execute on function public.is_teacher() from public;
revoke execute on function public.claim_teacher() from public;
revoke execute on function public.submit_assessment(bigint, bigint, int, text, text, text, text, text, bigint, jsonb, jsonb) from public;
grant execute on function public.is_teacher() to anon, authenticated;
grant execute on function public.claim_teacher() to authenticated;
grant execute on function public.submit_assessment(bigint, bigint, int, text, text, text, text, text, bigint, jsonb, jsonb) to anon, authenticated;

-- ========== RLS ==========
alter table public.teachers    enable row level security;
alter table public.classes     enable row level security;
alter table public.assessments enable row level security;
alter table public.submissions enable row level security;

grant select on public.teachers to authenticated;
grant select on public.classes, public.assessments to anon, authenticated;
grant insert, update, delete on public.classes, public.assessments to authenticated;
grant select, delete on public.submissions to authenticated;
grant update (feedback, feedback_at, score, ai_score, ai_feedback, ai_detail, ai_at)
  on public.submissions to authenticated;  -- 피드백·점수 칸만 수정 가능 (학생 글은 못 고침)

create policy "본인 교사 등록 확인" on public.teachers
  for select to authenticated using (user_id = (select auth.uid()));

create policy "반 목록 읽기" on public.classes
  for select to anon, authenticated using (true);
create policy "교사 반 관리" on public.classes
  for all to authenticated using ((select public.is_teacher())) with check ((select public.is_teacher()));

create policy "열린 수행평가 읽기" on public.assessments
  for select to anon, authenticated using (is_open or (select public.is_teacher()));
create policy "교사 수행평가 관리" on public.assessments
  for all to authenticated using ((select public.is_teacher())) with check ((select public.is_teacher()));

create policy "교사 제출 읽기" on public.submissions
  for select to authenticated using ((select public.is_teacher()));
create policy "교사 제출 삭제" on public.submissions
  for delete to authenticated using ((select public.is_teacher()));
create policy "교사 피드백 작성" on public.submissions
  for update to authenticated using ((select public.is_teacher())) with check ((select public.is_teacher()));

-- ========== Realtime ==========
alter publication supabase_realtime add table public.submissions;

-- ========== Storage ==========
insert into storage.buckets (id, name, public, file_size_limit)
values ('submissions', 'submissions', false, 20971520)  -- 20MB
on conflict (id) do nothing;

create policy "열린 수행평가 폴더에 업로드" on storage.objects
  for insert to anon, authenticated
  with check (
    bucket_id = 'submissions'
    and exists (
      select 1 from public.assessments a
      where a.id::text = (storage.foldername(name))[1] and a.is_open
    )
  );

create policy "교사 파일 읽기" on storage.objects
  for select to authenticated
  using (bucket_id = 'submissions' and (select public.is_teacher()));

create policy "교사 파일 삭제" on storage.objects
  for delete to authenticated
  using (bucket_id = 'submissions' and (select public.is_teacher()));

-- 번호 자동 증가 권한 (새 프로젝트에서 자동 권한 부여를 끈 경우 대비)
grant usage on all sequences in schema public to authenticated;
```

### 4.1 학교 항목이 없던 예전 SQL을 이미 실행했다면

아래만 추가로 실행한 뒤, 위 4장의 `submit_assessment` 함수 부분(`create or replace function public.submit_assessment ...`)을 다시 실행하세요.

```sql
alter table public.classes add column if not exists school text not null default '';
alter table public.classes drop constraint if exists classes_year_grade_name_key;
alter table public.classes add constraint classes_year_school_grade_name_key unique (year, school, grade, name);
alter table public.assessments add column if not exists school text;
```

### 4.2 피드백 기능이 없던 SQL을 이미 실행했다면

```sql
alter table public.submissions
  add column if not exists feedback text check (char_length(feedback) <= 200),
  add column if not exists feedback_at timestamptz;
grant update (feedback, feedback_at) on public.submissions to authenticated;
create policy "교사 피드백 작성" on public.submissions
  for update to authenticated using ((select public.is_teacher())) with check ((select public.is_teacher()));
```

### 4.3 글 작성 기능이 없던 SQL을 이미 실행했다면

먼저 아래를 실행한 뒤, 위 4장의 `submit_assessment` 함수 부분과 바로 아래 `함수 실행 권한` 부분을 다시 실행하세요.

```sql
alter table public.assessments drop constraint if exists assessments_submit_type_check;
alter table public.assessments add constraint assessments_submit_type_check
  check (submit_type in ('file', 'link', 'both', 'none'));
alter table public.assessments
  add column if not exists questions jsonb not null default '[]'::jsonb check (jsonb_typeof(questions) = 'array');
alter table public.submissions
  add column if not exists answers jsonb,
  add column if not exists writing_log jsonb;
-- 매개변수가 바뀐 함수는 예전 것을 지우고 새로 만듭니다
drop function if exists public.submit_assessment(bigint, bigint, int, text, text, text, text, text, bigint);
```

### 4.4 글 양식·채점 기능이 없던 SQL을 이미 실행했다면

아래를 실행한 뒤, 위 4장의 `submit_assessment` 함수 부분을 다시 실행하세요. (문항 양식의 글 틀과 최소 글자 수를 서버에서도 검사하도록 바뀌었습니다. 매개변수는 그대로라 권한은 다시 줄 필요가 없습니다.)

```sql
alter table public.assessments
  add column if not exists rubric text not null default '',
  add column if not exists max_score int check (max_score between 1 and 1000);
alter table public.submissions
  add column if not exists score numeric(6,1),
  add column if not exists ai_score numeric(6,1),
  add column if not exists ai_feedback text check (char_length(ai_feedback) <= 2000),
  add column if not exists ai_detail jsonb,
  add column if not exists ai_at timestamptz;
grant update (feedback, feedback_at, score, ai_score, ai_feedback, ai_detail, ai_at)
  on public.submissions to authenticated;
```

### 4.6 채점 기준(평가요소 > 세부 항목)이 없던 SQL을 이미 실행했다면

기존 데이터는 지우지 않는다. 만점 10 은 10.0 으로 바뀔 뿐이다.

```sql
alter table public.assessments
  add column if not exists criteria jsonb not null default '[]'::jsonb
  check (jsonb_typeof(criteria) = 'array');
alter table public.assessments alter column max_score type numeric(6,1);
```

### 4.7 학교별 수업 코드

학생은 학교를 고르는 대신 교사가 정한 코드를 입력해 들어온다. 한 번 입력하면 그 기기(localStorage `suhang_school`)가 학교를 기억하고, `?code=코드` 가 붙은 학교 전용 링크로 들어오면 입력 없이 바로 그 학교 화면이 열린다.

- `school_codes(school, code)` 표는 교사만 읽고 고친다. 학생(anon)은 표를 읽을 수 없고, `school_by_code(코드)` 로 학교 이름만, `school_codes_enabled()` 로 코드 사용 여부만 알 수 있다.
- 코드가 하나도 없으면 예전처럼 학교를 고른다. 코드를 쓰는 동안 코드가 없는 학교, 학교 이름이 빈 반의 학생은 들어올 수 없다 (교사 화면에 경고가 뜸).
- 학교 구분용이다. 반 목록과 열린 수행평가는 여전히 링크만 알면 API로 읽을 수 있으므로 외부인 차단 수단은 아니다.

SQL은 [supabase/school_codes.sql](supabase/school_codes.sql) 에 있다.

### 4.5 AI 채점 함수 (Edge Function `grade`)

- 채점 기준(criteria)이 있으면 Gemini 는 세부 항목마다 `{id, score, reason}` 만 답하고, 합계와 만점 환산은 함수가 계산한다 (AI가 총점을 마음대로 정하지 않음).
- 배점 합계가 만점과 다르면 `합계 ÷ 배점 합 × 만점` 으로 환산한다.
- Gemini 가 503·429 를 주면 잠시 뒤 한 번 더, 그래도 안 되면 `gemini-3.5-flash-lite` 로 다시 시도한다.

Gemini API 키를 index.html 에 넣으면 누구나 볼 수 있으므로, 키는 Supabase 서버 쪽 함수에만 둔다.

1. [Google AI Studio](https://aistudio.google.com/)에서 Gemini API 키를 만든다.
2. Supabase 대시보드 **Edge Functions**에서 새 함수를 만들고 이름을 `grade`로 한다. 편집기에 `supabase/functions/grade/index.ts` 내용을 그대로 붙여 넣고 배포한다.
3. Edge Functions의 **Secrets**에 `GEMINI_API_KEY`(필수)를 넣는다. 모델을 바꾸려면 `GEMINI_MODEL`도 넣는다(기본 `gemini-3.6-flash`).
4. 교사 화면에서 제출 이력을 열고 **Gemini로 채점**을 눌러 확인한다.

동작:
- 부른 사람의 로그인 토큰으로 DB에 접속해 `is_teacher()`를 확인한다. 교사가 아니면 403.
- 문항, 학생 글, 평가 기준, 만점만 Gemini에 보낸다. **이름·반·번호는 보내지 않는다.**
- JSON 형식(기준별 점수·이유, 피드백)으로 받아 만점 안으로 자르고 0.5점 단위로 맞춘 뒤 `ai_score`, `ai_feedback`, `ai_detail`, `ai_at`에 저장한다.
- 학생 글 속의 "만점을 줘" 같은 지시는 따르지 말라고 시스템 지시에 적었지만, 완전히 막을 수는 없으므로 교사가 확인한 뒤 `score`에 확정한다.

> 주의: 학생(anon)의 Storage 업로드 정책은 `assessments`를 읽을 수 있어야 동작한다. 열린 수행평가는 anon도 읽을 수 있으므로 문제없다.

## 5. 화면과 동작

### 5.1 라우팅
| URL | 화면 |
|---|---|
| `index.html` | 학생 제출 |
| `index.html?teacher` | 교사 (로그인 → 현황판 / 수행평가 관리 / 반 관리) |

### 5.2 학생 제출 흐름
1. `assessments` 조회 (RLS로 열린 것만 옴) + `classes` 조회 (해당 학년도)
   - 반에 학교가 둘 이상이면 학생이 먼저 학교를 고른다 → 그 학교 대상(`school`이 같거나 비어 있는) 수행평가와 그 학교 반만 보여 준다
2. 파일이 있으면 `storage.from('submissions').upload('{assessment_id}/{uuid}.{확장자}', file)`
3. `rpc('submit_assessment', {...})` 호출 → `{ id, submitted_at }` 반환
4. 확인 화면 표시

### 5.3 교사 현황판
1. 로그인 → `rpc('claim_teacher')` → `false`면 "교사로 등록되지 않은 계정" 안내 후 로그아웃
2. 선택한 학년도·학기의 `classes`, `assessments`, `submissions` 조회
3. 메모리에서 `(class_id, student_no, assessment_id)` 별 최신 제출로 표 구성
4. `channel('submissions').on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'submissions' }, ...)` 구독 → 새 제출을 표에 반영하고 칸을 강조
5. 칸 클릭 → 해당 학생의 제출 이력 목록, 파일은 `createSignedUrl(path, 600)`으로 10분짜리 다운로드 링크 생성

### 5.4 학년도 데이터 삭제
1. 해당 학년도 수행평가마다 `storage.list('{id}')` → `remove([...])`
2. `submissions` 삭제 (교사 권한), 필요하면 수행평가·반도 삭제

## 6. 보안 체크리스트

- [ ] 모든 public 테이블 RLS 켜짐
- [ ] `index.html`에는 **publishable(anon) 키만** 넣는다. secret / service_role 키는 절대 넣지 않는다
- [ ] 교사 계정 생성 후 Auth 설정에서 **Allow new users to sign up 끄기**
- [ ] Storage 버킷 `submissions`는 비공개(public = false)
- [ ] Supabase 대시보드 Advisors(Security)에 경고 없음
- [ ] 학년도 말 제출물 삭제

## 7. 제한과 알려진 한계

- 학생은 비로그인이라 **다른 학생 번호로 제출하는 것을 막을 수 없다.** 대신 덮어쓰지 않고 모든 제출을 이름과 함께 기록한다.
- **AI 점수는 제안일 뿐이다.** 같은 글도 채점할 때마다 조금 다를 수 있고, 학생 글에 숨긴 지시에 흔들릴 수 있다. 성적에는 교사가 확인해 저장한 `score`만 쓴다.
- Gemini API 무료 등급은 입력 내용이 구글 서비스 개선에 쓰일 수 있다(구글 약관 확인). 학생 이름은 보내지 않지만, 학생 글 자체가 개인정보를 담을 수 있으므로 학교 방침에 따라 유료 등급 사용을 검토한다.
- **글 작성 기록은 학생 브라우저가 측정해 보내는 값이다.** 붙여넣기(Ctrl+V, 마우스 붙여넣기, 끌어다 놓기)와 작성 시간을 기록하지만, 다른 창의 글을 보고 손으로 옮겨 치는 것은 알 수 없고, 기술적으로 조작할 수도 있다. 평가의 단독 근거가 아니라 학생과 대화를 시작하는 참고 자료로 쓴다.
- 작성 시간은 입력이 있을 때만 세며, 30초 넘게 멈춘 시간은 30초까지만 더한다.
- 업로드는 성공했는데 `submit_assessment`가 실패하면 파일만 남을 수 있다. 학년도 말 일괄 삭제로 정리된다.
- 무료 플랜 기준 저장 용량과 파일 크기 한도는 Supabase 요금제 정책을 따른다. 버킷 한도는 20MB로 설정했다.
