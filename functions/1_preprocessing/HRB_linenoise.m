function [EEG] = HRB_linenoise(EEG, opt)
% HRB_LINENOISE - Performs Line-Noise Rejection using Zapline-Plus or FIR Notch filter
%
% Usage:
%   >>> EEG = HRB_linenoise(EEG, 'Method', "zapline", 'ZapChunkLength', 0, 'ZapAdaptiveNRemove', true);
%   >>> EEG = HRB_linenoise(EEG, 'Method', "notch", 'NotchFreq', 50, 'NotchHarmonics', [1 2 3]);
%
% Parameters:
%   EEG (struct): EEG struct using EEGLAB structure system
%
% Other Parameters:
%   Method (string): "zapline" or "notch"
%
%   -- Zapline-Plus Options --
%   ZapNoiseFreqs : numeric array of noise frequencies in Hz (default 50; e.g. 60 or [50 100]),
%                   "line" (automatic choice between 50 and 60 Hz) or "auto" (search 17-99 Hz).
%                   With "line", ZapLine-plus (releases up to 1.2.1) can stop with an index
%                   error while searching for the line frequency: prefer a numeric value.
%   ZapDetectorThreshold (double): Auto noise detector threshold (default 4)
%   ZapChunkLength (double): Length of chunks in seconds. 0 = automatic detection (default 0)
%   ZapAdaptiveNRemove (logical): Automatic adaptation of number of removed components (default true)
%   ZapFixedNRemove (double): Minimum/fixed number of components to remove (default 1)
%   ZapAdaptiveSigma (logical): Automatic adaptation of noiseCompDetectSigma (default true)
%   ZapSigmaThresh (double): Initial sigma threshold for outlier detection (default 3)
%   ZapPlot (logical): Plot Zapline results (default false)
%   ZapIsolate (logical): Run pop_zapline_plus in a separate MATLAB process
%                         so that a crash becomes the error
%                         HRB:ZaplineCrashed (default false)
%
%   -- Notch Options --
%   NotchFreq (double): Base line frequency to remove (e.g., 50 or 60)
%   NotchWidth (double): Bandwidth of the notch filter (e.g., 2)
%   NotchHarmonics (double array): Multipliers for the base frequency (e.g. [1 2 3] for 50, 100, 150 Hz)
%   NotchFiltOrder (double): Optional manual FIR filter order (must be even).
%   NotchPlot (logical): Plot filter frequency response
%
% Authors: Ettore Napoli, University of Bologna, 2026

arguments(Input)
    EEG struct
    % Method selection
    opt.Method string {mustBeMember(opt.Method, ["zapline", "notch"])}

    % Zapline parameters
    opt.ZapNoiseFreqs
    opt.ZapDetectorThreshold double
    opt.ZapChunkLength double
    opt.ZapAdaptiveNRemove logical
    opt.ZapFixedNRemove double
    opt.ZapAdaptiveSigma logical
    opt.ZapSigmaThresh double
    opt.ZapPlot logical
    opt.ZapIsolate logical

    % Notch parameters
    opt.NotchFreq double
    opt.NotchWidth double
    opt.NotchHarmonics double
    opt.NotchFiltOrder double
    opt.NotchPlot logical

    % Save options
    opt.Save logical
    opt.SaveName string
    opt.OutputFolder string

    % Log options
    opt.LogEnabled logical
    opt.LogLevel double {mustBeInteger, mustBeInRange(opt.LogLevel, 0, 6)}
    opt.LogToFile logical
    opt.LogFileDir string
    opt.LogFileName string
end

%% Constants
module = "preprocessing";

%% Parsing Arguments
config = HRB_loadConfig(module, "linenoise", opt);

%% Logger
logConfig = HRB_loadConfig(module, "logging", opt);
log = HRB_loggerSetUp(module, logConfig);

%% Output folder
if config.OutputFolder == "" && config.Save
    gcfg = HRB_loadConfig("general", "save");
    config.OutputFolder = gcfg.OutputFolder;
end

if config.Save && ~exist(config.OutputFolder, 'dir')
    mkdir(config.OutputFolder);
end

%% Apply Method
log.info(sprintf("Initiating Line-Noise Rejection using Method: %s", config.Method));

% ZapLine
if config.Method == "zapline"
    log.info("Preparing ZapLine plus parameters");

    % Parse Arguments for ZapLine
    nf = config.ZapNoiseFreqs;
    if isnumeric(nf)
        parsedNoiseFreqs = nf; %Explicit frequencies (50, [50, 100])
    elseif strcmpi(nf, "auto")
        parsedNoiseFreqs = []; % Auto search
    else
        parsedNoiseFreqs = char(nf); % line
        log.warning("ZapNoiseFreqs = ""line"": ZapLine-plus (releases up to 1.2.1) can stop with " + ...
            """Index exceeds the number of array elements"" when searching for the line " + ...
            "frequency. Set ZapNoiseFreqs to 50 or 60 to avoid it.");
    end


        % Format frequencies for safe logging
        freqsForLog = strjoin(string(config.ZapNoiseFreqs), ',');

        log.info(sprintf("Running pop_zapline_plus (Freqs: %s, DetThresh: %g, ChunkLen: %g, AdaptNRem: %d, FixedNRem: %g, AdaptSigma: %d, SigmaThresh: %g)", ...
            freqsForLog, ...
            config.ZapDetectorThreshold, ...
            config.ZapChunkLength, ...
            config.ZapAdaptiveNRemove, ...
            config.ZapFixedNRemove, ...
            config.ZapAdaptiveSigma, ...
            config.ZapSigmaThresh));

        zapArgs = {'noisefreqs', parsedNoiseFreqs, ...
            'coarseFreqDetectPowerDiff', config.ZapDetectorThreshold, ...
            'chunkLength', config.ZapChunkLength, ...
            'adaptiveNremove', double(config.ZapAdaptiveNRemove), ...
            'fixedNremove', config.ZapFixedNRemove, ...
            'adaptiveSigma', double(config.ZapAdaptiveSigma), ...
            'noiseCompDetectSigma', config.ZapSigmaThresh, ...
            'plotResults', double(config.ZapPlot)};
        if config.ZapIsolate
            log.info("ZapIsolate=true: running pop_zapline_plus in a separate MATLAB process");
            EEG = local_zapline_isolated(EEG, zapArgs);
        else
            EEG = pop_zapline_plus(EEG, zapArgs{:});
        end

        % Notch
    elseif config.Method == "notch"
        log.info("Running pop_eegfiltnew (Notch)");

        % Iterate through specified harmonics
        for h = config.NotchHarmonics(:).'
            centerFreq = config.NotchFreq*h;
            locutoff = centerFreq - (config.NotchWidth / 2);
            hicutoff = centerFreq + (config.NotchWidth / 2);

            nyquist = EEG.srate/2;
            if hicutoff >= nyquist
                log.warning(sprintf("Skipping notch @ %g Hz: upper edge %.1f >= Nyquist %.1f (srate=%g)", ...
                    centerFreq, hicutoff, nyquist, EEG.srate));
                continue;
            end

            log.info(sprintf("Applying notch filter around %d Hz (locutoff: %.1f, hicutoff: %.1f)", centerFreq, locutoff, hicutoff));

            % Set up filter order argument
            if isempty(config.NotchFiltOrder)
                filtOrderArg = {};
            else
                filtOrderArg = {'filtorder', config.NotchFiltOrder};
            end

            % Run notch
            EEG = pop_eegfiltnew(EEG, ...
                'locutoff', locutoff, ...
                'hicutoff', hicutoff, ...
                'revfilt', 1, ...
                'plotfreqz', config.NotchPlot, ...
                filtOrderArg{:});
        end
end
EEG.etc.HRB.linenoise = struct('method', char(config.Method));

%% Save
if config.Save
    log.info("Saving line noise rejected data");
    if config.SaveName == ""
        final_name = EEG.setname + "_linenoise";
    else
        final_name = config.SaveName;
    end

    logParams = unpackStruct(logConfig);
    HRB_saveData(EEG, "Name",final_name, "Folder", module, "OutputFolder", config.OutputFolder, logParams{:});
end

log.info("Line noise rejection completed")
end

% Helper
function EEG = local_zapline_isolated(EEG, zapArgs)
% Run pop_zapline_plus in a child MATLAB (-batch). A segfault kills only the
% child: here it becomes a typed MATLAB error (HRB:ZaplineCrashed) that
% HRB_runPipeline records as a failed universe instead of losing the run.
tmpDir = tempname; mkdir(tmpDir);
cleanupObj = onCleanup(@() rmdir(tmpDir, 's'));
inFile  = fullfile(tmpDir, 'in.mat');
outFile = fullfile(tmpDir, 'out.mat');
p = path;   % child gets the same path (EEGLAB + plugins)
save(inFile, 'EEG', 'zapArgs', 'p', '-v7.3');
cmd = sprintf(['load(''%s''); path(p); EEG = pop_zapline_plus(EEG, zapArgs{:}); ' ...
               'save(''%s'', ''EEG'', ''-v7.3'');'], inFile, outFile);
matlabExe = fullfile(matlabroot, 'bin', 'matlab');
[status, out] = system(sprintf('"%s" -batch "%s"', matlabExe, cmd));
if status ~= 0 || ~isfile(outFile)
    tailOut = strtrim(out(max(1, end-1000):end));
    error("HRB:ZaplineCrashed", ...
        "pop_zapline_plus failed in the isolated process (exit %d). Last output:\n%s", status, tailOut);
end
S = load(outFile, 'EEG');
EEG = S.EEG;
end

