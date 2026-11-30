function [EEG] = HRB_hardBadChannels(EEG, opt)
% HRB_HARDBADCHANNELS - Remove OBJECTIVELY broken channels before line-noise
%   removal (PREP-style, minimal): flat channels and line-extreme channels.
%   Not a multiverse axis: it removes channels no method would keep, so that
%   ZapLine's spatial decomposition is not destabilised. Predictor is SPECTRAL line power, not variance (learnings).
%   The full montage is stashed in EEG.etc.HRB.refChanlocs (if not already
%   there): HRB_interpChannels restores these channels downstream.
%
% Usage:
%   >>> EEG = HRB_hardBadChannels(EEG)
%   >>> EEG = HRB_hardBadChannels(EEG, 'LineRatio', 50)
%
% Other Parameters:
%   FlatStd (double): [uV] std below which a channel is flat. Default 0.1.
%   LineFreq (double): [Hz] line frequency. Default 50.
%   LineHalfBand (double): [Hz] half width of the line band. Default 0.5.
%   LineRatio (double): channel line power / median channel line power
%       above which a channel is line-extreme. Default 50
%   SaveExcludedChannels (logical): save the excluded-channel list.
%
% Authors: Ettore Napoli, University of Bologna, 2026
arguments (Input)
    EEG struct
    opt.FlatStd double
    opt.LineFreq double
    opt.LineHalfBand double
    opt.LineRatio double
    opt.SaveExcludedChannels logical
    opt.Save logical
    opt.SaveName string
    opt.OutputFolder string
    opt.LogEnabled logical
    opt.LogLevel double {mustBeInteger, mustBeInRange(opt.LogLevel,0,6)}
    opt.LogToFile logical
    opt.LogFileDir string
    opt.LogFileName string
end
    module = "preprocessing";
    config = HRB_loadConfig(module, "hardBadChannels", opt);
    logConfig = HRB_loadConfig(module, "logging", opt);
    log = HRB_loggerSetUp(module, logConfig);

    if EEG.trials > 1
        error("HRB:hardBadChannels:Epoched", "Run HRB_hardBadChannels on continuous data (before epoching).");
    end

    % Stash the full montage for HRB_interpChannels
    if ~isfield(EEG.etc, "HRB") || ~isfield(EEG.etc.HRB, "refChanlocs")
        EEG.etc.HRB.refChanlocs = EEG.chanlocs;
    end

    labels = {EEG.chanlocs.labels};
    nCh    = EEG.nbchan;

    % 1) Flat channels
    chStd  = std(double(EEG.data), 0, 2);
    isFlat = chStd < config.FlatStd;

    % 2) Line-extreme channels (channel-wise Welch, 4 s windows, 50% overlap)
    winLen  = min(EEG.pnts, round(4 * EEG.srate));
    [~, f]  = pwelch(double(EEG.data(1,:)), hann(winLen), round(winLen/2), [], EEG.srate);
    inBand  = f >= config.LineFreq - config.LineHalfBand & f <= config.LineFreq + config.LineHalfBand;
    ratio   = zeros(nCh, 1);
    isLine  = false(nCh, 1);
    if ~any(inBand)
        log.warning(sprintf("No PSD bins in %g +/- %g Hz (srate=%g): line criterion skipped.", ...
            config.LineFreq, config.LineHalfBand, EEG.srate));
    else
        linePow = zeros(nCh, 1);
        for ch = 1:nCh
            pxx = pwelch(double(EEG.data(ch,:)), hann(winLen), round(winLen/2), [], EEG.srate);
            linePow(ch) = mean(pxx(inBand));
        end
        ratio  = linePow ./ median(linePow(~isFlat));
        isLine = ratio > config.LineRatio;
    end

    bad = find(isFlat | isLine);
    for k = bad(:)'
        log.info(sprintf("Hard-bad %s: std=%.3g uV, line ratio=%.1fx median (flat=%d, line=%d)", ...
            labels{k}, chStd(k), ratio(k), isFlat(k), isLine(k)));
    end
    chans_excluded = labels(bad);
    log.info("Hard-bad channels excluded: " + strjoin(chans_excluded, ', '));

    if ~isempty(bad)
        EEG = pop_select(EEG, 'nochannel', bad);
        EEG = eeg_checkset(EEG);
    end

    % Provenance
    EEG.etc.HRB.hardBadChannels = struct('removed', {chans_excluded}, ...
        'flat', {labels(isFlat)}, 'lineExtreme', {labels(isLine)}, ...
        'lineRatio', ratio(bad)', 'criteria', struct('FlatStd', config.FlatStd, ...
        'LineFreq', config.LineFreq, 'LineRatio', config.LineRatio));

    if config.SaveExcludedChannels
        logParams = unpackStruct(logConfig);
        HRB_saveData(chans_excluded, "Name", sprintf("%s_%s", config.SaveName, "HardBadChannels"), ...
            "Folder", module, "OutputFolder", config.OutputFolder, logParams{:});
    end
    if config.Save
        logParams = unpackStruct(logConfig);
        HRB_saveData(EEG, "Name", config.SaveName, "Folder", module, "OutputFolder", config.OutputFolder, logParams{:});
    end
end