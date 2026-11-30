function R = HRB_pipelineReportFromDisk(runRoot, manifest, opt)
%HRB_pipelineReportFromDisk  Rebuild the pipeline report of a run from its output folder.
%
%  Use it when the results returned by HRB_runDataset are not available,
%  for example after MATLAB stopped during a run. It returns the same
%  columns as HRB_pipelineReport(Format="long"), so its output can be passed
%  to HRB_universePaths:
%      rep = HRB_pipelineReportFromDisk(runRoot, manifest);
%      P   = HRB_universePaths(runRoot, manifest, rep);
%      R   = HRB_reorgByUniverse(runRoot, P);
%
%  HOW EACH SUBJECT x UNIVERSE IS CLASSIFIED (first source that applies)
%    1. Subject ledger <runRoot>/HRB_results/<subject>.mat, written by
%       HRB_runDataset when a subject ends: the exact status, step, error
%       message, error identifier and failing function. If the subject failed
%       before its pipeline started, every universe is "dataset_failed".
%    2. Final dataset <subject>_<universe>.set found in the subject folder:
%       "ok".
%    3. HRB_failure.txt, written by HRB_runPipeline when a step fails, in a
%       folder of the universe's branch (from the deepest folder up to
%       "shared"): "universe_failed" with the recorded step, message,
%       identifier and function. If more than one is found, the most recent
%       is used. This covers a subject that was still running.
%    4. Preprocessing logs (preprocessing/HRB_preprocessing.log) on the
%       branch, deepest first, for runs made without HRB_failure.txt:
%      - a message reporting an empty dataset (e.g. "All N epochs rejected",
%        "empty dataset", "degenerate universe") -> "universe_failed", with
%        an error message containing "empty", which HRB_universePaths reports
%        as "degenerate";
%      - any other [ERROR] line -> "universe_failed".
%    5. Nothing found -> "universe_failed" (the universe was not reached).
%
%  NOTES
%    - Sources 2 and 4 apply to preprocessing pipelines whose final step
%      saves the dataset; sources 1 and 3 apply to any pipeline.
%    - Source 4 recognises empty datasets from a fixed set of phrases; an
%      error logged with other wording is reported as a failure, with the
%      failing function in failed_step_fn.
%    - Subjects excluded in the subject map (exclude = 1) have no ledger and
%      are not reported as "skipped".
%    - step is NaN when the status comes from sources 2, 4 or 5.
%
%  INPUT
%    runRoot   string   run output folder
%    manifest  table    output of HRB_universeManifest(runRoot)
%
%  NAME-VALUE
%    Subjects    string   subjects to report (as in the subject map or as
%                         folder names). Default: every folder in runRoot
%                         except "shared" and "HRB_results"
%    OutputFile  string   if not empty, also write the table to this CSV file
%
%  OUTPUT  table, one row per subject x universe:
%    subj_id         subject (folder name)
%    universe_label  universe, branch names separated by "/"
%    status          "ok" | "universe_failed" | "dataset_failed"
%    step            index of the failing step (NaN if unknown)
%    error_msg       error message ("" if ok)
%    universe_id     universe, branch names separated by "_"
%    failed_step_fn  function of the failing step ("" if unknown)
%    error_id        error identifier ("" if unknown)
%    evidence        source of the status: "ledger" | "set" | "failure" |
%                    "log" | "none"
%
%  See also: HRB_pipelineReport, HRB_universePaths, HRB_runDataset,
%            HRB_runPipeline
%
% Author: Ettore Napoli - University of Bologna, 2026

arguments (Input)
    runRoot        (1,1) string
    manifest       table
    opt.Subjects   (1,:) string = strings(1,0)
    opt.OutputFile (1,1) string  = ""
end

runRootC = char(runRoot);

% --- Axis columns (order == folder nesting == JSON order) ---
axisCols = string(manifest.Properties.VariableNames);
axisCols = cellstr(axisCols(axisCols ~= "universe_label"));
uidU     = string(manifest.universe_label);
nU       = height(manifest);
uidS     = strings(nU,1);
axisVals = cell(nU,1);
for u = 1:nU
    vals        = string(manifest{u, axisCols});
    axisVals{u} = cellstr(vals);
    uidS(u)     = strjoin(vals, "/");
end

% --- Subjects: discover or clean ---
if isempty(opt.Subjects)
    d = dir(runRootC);
    d = d([d.isdir] & ~startsWith({d.name}, '.'));
    subjFolders = string({d.name});
    subjFolders = subjFolders(~ismember(subjFolders, ["shared", "HRB_results"]));
else
    subjFolders = replace(opt.Subjects, ["_"," "], "-");
end
subjFolders = subjFolders(:)';
if isempty(subjFolders)
    error("HRB:NoSubjects", "No subject folders found under %s.", runRootC);
end

% --- Scan ---
nRows          = numel(subjFolders) * nU;
subj_id        = strings(nRows,1);
universe_label = strings(nRows,1);
status         = strings(nRows,1);
stepCol        = nan(nRows,1);
error_msg      = strings(nRows,1);
universe_id    = strings(nRows,1);
failed_step_fn = strings(nRows,1);
error_id = strings(nRows, 1);

r = 0;
evidence = strings(nRows,1);
for s = 1:numel(subjFolders)
    subjF   = subjFolders(s);
    subjDir = fullfile(runRootC, char(subjF));
    allSet   = dir(fullfile(subjDir, "**", "*.set"));
    setNames = string({allSet.name});
    led      = local_read_ledger(fullfile(runRootC, 'HRB_results', char(subjF + ".mat")));

    for u = 1:nU
        r = r + 1;
        subj_id(r)        = subjF;
        universe_label(r) = uidS(u);
        universe_id(r)    = uidU(u);

        % (1) Ledger HRB_results/<subj>.mat (HRB_runDataset): exact status
        if ~isempty(led)
            if led.datasetFailed
                status(r) = "dataset_failed";  error_msg(r) = led.datasetMsg;
                evidence(r) = "ledger";
                continue
            end
            j = find(led.labels == uidS(u), 1);
            if ~isempty(j)
                status(r) = led.status(j);  stepCol(r) = led.step(j);
                error_msg(r) = led.msg(j);  error_id(r) = led.id(j);
                failed_step_fn(r) = led.fn(j);  evidence(r) = "ledger";
                continue
            end
        end

        % (2) Terminal .set -> ok
        if any(setNames == subjF + "_" + uidU(u) + ".set")
            status(r) = "ok";  error_msg(r) = "";  evidence(r) = "set";
            continue
        end

        % Folders on this universe's branch, DEEPEST first, + shared.
        av  = axisVals{u};
        nAx = numel(av);
        branchDirs = cell(1, nAx + 1);
        for k = nAx:-1:1
            parts = [{runRootC}, {char(subjF)}, av(1:k)];
            branchDirs{nAx - k + 1} = fullfile(parts{:});
        end
        branchDirs{end} = fullfile(runRootC, char(subjF), 'shared');

        % (3) HRB_failure.txt (HRB_runPipeline): exact, also for BST steps
        fh = local_newest_failure(branchDirs);
        if ~isempty(fh)
            status(r) = "universe_failed";  stepCol(r) = str2double(fh.step);
            error_msg(r) = fh.message;  error_id(r) = fh.error_id;
            failed_step_fn(r) = fh.function;  evidence(r) = "failure";
            continue
        end

        % (4) Preprocessing log signatures (heuristic, runs without HRB_failure.txt)
        logPaths = cellfun(@(d) fullfile(d, 'preprocessing', 'HRB_preprocessing.log'), ...
                           branchDirs, 'UniformOutput', false);
        [status(r), error_msg(r), failed_step_fn(r), error_id(r), evidence(r)] = local_classify(logPaths);
    end
end

R = table(subj_id, universe_label, status, stepCol, error_msg, universe_id, failed_step_fn, error_id, evidence, ...
    'VariableNames', {'subj_id','universe_label','status','step','error_msg', ...
                      'universe_id','failed_step_fn', 'error_id', 'evidence'});

fprintf(['[HRB_pipelineReportFromDisk] %d subjects x %d universes = %d rows\n' ...
         '  ok %d | universe_failed %d  (of which degenerate ~%d) | dataset_failed %d\n' ...
         '  evidence: ledger %d | set %d | failure %d | log %d | none %d\n'], ...
    numel(subjFolders), nU, height(R), ...
    sum(R.status=="ok"), sum(R.status=="universe_failed"), ...
    sum(contains(R.error_msg, "empty", "IgnoreCase", true)), sum(R.status=="dataset_failed"), ...
    sum(R.evidence=="ledger"), sum(R.evidence=="set"), sum(R.evidence=="failure"), ...
    sum(R.evidence=="log"), sum(R.evidence=="none"));

if strlength(opt.OutputFile) > 0
    writetable(R, char(opt.OutputFile));
    fprintf("[HRB_pipelineReportFromDisk] Written to %s\n", opt.OutputFile);
end
end


%% helpers
function [status, emsg, stepfn, errId, src] = local_classify(logPaths)
% Walk candidate logs (deepest first); first with a signature wins.
status = "universe_failed";  emsg = "";  stepfn = ""; errId = ""; src = "none";

degPat = ['[^\n]*(degenerate universe|empty dataset|0 retained|' ...
          'no data retained|all\s+\d+\s+epochs rejected)[^\n]*'];

for i = 1:numel(logPaths)
    lf = logPaths{i};
    if ~isfile(lf), continue; end
    txt = fileread(lf);

    % (a) degenerate at ANY step
    degLine = regexp(txt, degPat, 'match', 'once', 'ignorecase');
    if ~isempty(degLine)
        src = "log";
        stepfn = local_fn_of(degLine);
        tok = regexp(txt, 'All\s+(\d+)\s+epochs rejected', 'tokens', 'once', 'ignorecase');
        if ~isempty(tok)   % rejepochs: reconstruct the exact thrown message
            errId = "HRB:AllEpochsRejected";
            emsg = "All " + string(tok{1}) + ...
                   " epochs rejected: degenerate universe, empty dataset, no data retained.";
        else               % other step: keep logged text, ensure "empty" for downstream
            emsg = local_msg_of(degLine);
            if ~contains(emsg, "empty", "IgnoreCase", true)
                emsg = emsg + " (empty dataset: degenerate universe)";
            end
        end
        return
    end

    % (b) real crash
    errLine = regexp(txt, '[^\n]*\[ERROR[^\n]*', 'match', 'once');
    if ~isempty(errLine)
        src = "log";
        emsg   = local_msg_of(errLine);
        stepfn = local_fn_of(errLine);
        return
    end
end

emsg = "no degenerate/error signature on branch — incomplete upstream (subject may still be running)";
end

function fn = local_fn_of(line)
fn = "";
t  = regexp(string(line), '\[([A-Za-z_]\w*)\.m\]', 'tokens', 'once');
if ~isempty(t), fn = string(t{1}); end
end

function m = local_msg_of(line)
line = string(line);
if contains(line, " : "), m = strtrim(extractAfter(line, " : ")); else, m = strtrim(line); end
end


function led = local_read_ledger(f)
% Read a HRB_results/<subj>.mat ledger (HRB_runDataset) into one row per
% universe. [] if absent or unreadable: disk classification is used then.
led = [];
if ~isfile(f), return; end
try
    L = load(f, 'res', 'names');
catch ME
    warning("HRB:LedgerUnreadable", "Ignoring unreadable ledger %s: %s", f, ME.message);
    return
end
if ~isfield(L, 'res') || ~isfield(L, 'names')
    warning("HRB:LedgerUnreadable", "Ignoring ledger without res/names: %s", f);
    return
end
led = struct('datasetFailed', ~iscell(L.res), 'datasetMsg', "", ...
             'labels', strings(0,1), 'status', strings(0,1), 'step', zeros(0,1), ...
             'msg', strings(0,1), 'id', strings(0,1), 'fn', strings(0,1));
if led.datasetFailed
    if isfield(L.res, 'error'), led.datasetMsg = string(L.res.error); end
    return
end
n = numel(L.res);
led.labels = replace(string(L.names(:)), "\", "/");
led.status = repmat("ok", n, 1);
led.step   = nan(n, 1);
led.msg    = strings(n, 1);
led.id     = strings(n, 1);
led.fn     = strings(n, 1);
for j = 1:n
    u = L.res{j};
    if isfield(u, 'HRB_failed') && u.HRB_failed
        led.status(j) = "universe_failed";
        if isfield(u, 'HRB_step'),     led.step(j) = u.HRB_step;             end
        if isfield(u, 'HRB_error'),    led.msg(j)  = string(u.HRB_error);    end
        if isfield(u, 'HRB_errorId'),  led.id(j)   = string(u.HRB_errorId);  end
        if isfield(u, 'HRB_function'), led.fn(j)   = string(u.HRB_function); end
    end
end
end

function h = local_newest_failure(dirs)
% Newest HRB_failure.txt among the given folders, parsed; [] if none.
% In one run a branch holds at most one (a failed lineage stops), so
% older files on the same branch are stale leftovers of earlier runs.
h = [];
best = -Inf;
bestFile = '';
for i = 1:numel(dirs)
    f = fullfile(dirs{i}, 'HRB_failure.txt');
    if isfile(f)
        info = dir(f);
        if info.datenum > best
            best = info.datenum;
            bestFile = f;
        end
    end
end
if ~isempty(bestFile)
    h = local_read_failure(bestFile);
end
end

function h = local_read_failure(f)
% Parse the "key: value" header of HRB_failure.txt (up to the first blank line).
h = struct('subject', "", 'step', "", 'universe', "", 'function', "", ...
           'name', "", 'branch', "", 'error_id', "", 'message', "", 'time', "");
txt  = string(fileread(f));
head = extractBefore(txt, string([newline newline]));
if ismissing(head), head = txt; end
lines = splitlines(head);
for i = 1:numel(lines)
    kv = regexp(char(lines(i)), '^(\w+): ?(.*)$', 'tokens', 'once');
    if ~isempty(kv) && isfield(h, kv{1})
        h.(kv{1}) = string(kv{2});
    end
end
end