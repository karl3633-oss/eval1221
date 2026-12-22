-- =====================================================================
-- 수행평가 제출 현황판: Supabase 처음 설정 SQL (새 프로젝트에서 한 번만 실행)
-- Supabase 대시보드 > SQL Editor > New query 에 이 파일 내용을 전부 붙여 넣고 Run
-- (TRD.md 4장과 같은 내용입니다)
-- =====================================================================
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
-- 학교별 수업 코드는 supabase/school_codes.sql 을 이어서 실행 (TRD 4.7)
