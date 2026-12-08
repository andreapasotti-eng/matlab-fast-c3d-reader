function results = benchmark_c3d(nRepeats, doPlot)
%BENCHMARK_C3D Throughput & speedup benchmark for pure-MATLAB/Octave C3D readers.
%   RESULTS = BENCHMARK_C3D() generates synthetic C3D files across multiple sizes
%   inside TEMPDIR, runs warm-up + timed iterations for:
%     - Naive scalar per-marker loop baseline (1.0x reference)
%     - c3d_read_ultra_optimized_fixed
%     - c3d_read_safe_fast
%     - c3d_read_2gb_optimized
%     - ezc3dRead (automatically included if present on MATLAB/Octave path)
%   Prints a Markdown table ready for README.md, exports docs/benchmark_c3d.png
%   when an offscreen graphics backend is available, and cleans up temp files.

    if nargin < 1 || isempty(nRepeats), nRepeats = 3; end
    if nargin < 2 || isempty(doPlot), doPlot = true; end

    thisDir = fileparts(mfilename('fullpath'));
    repoRoot = fileparts(thisDir);
    addpath(fullfile(repoRoot, 'src'));
    addpath(fullfile(repoRoot, 'tests'));

    docsDir = fullfile(repoRoot, 'docs');
    if ~exist(docsDir, 'dir'), mkdir(docsDir); end

    hasEzc3d = (exist('ezc3dRead', 'file') ~= 0);

    cases = { ...
        'Small_Float',  struct('frames',  1500, 'markers', 20, 'analog',  8, 'apf', 10, 'scale', -0.1); ...
        'Medium_Float', struct('frames',  4500, 'markers', 40, 'analog', 16, 'apf', 10, 'scale', -0.1); ...
        'Medium_Int16', struct('frames',  4500, 'markers', 40, 'analog', 16, 'apf', 10, 'scale',  0.1); ...
        'Large_Float',  struct('frames', 10000, 'markers', 50, 'analog', 16, 'apf', 10, 'scale', -0.1)  ...
    };

    readerNames = {'naive_baseline', 'ultra_optimized_fixed', 'safe_fast', '2gb_optimized'};
    readerFns = {@c3d_read_naive_baseline, @c3d_read_ultra_optimized_fixed, @c3d_read_safe_fast, @c3d_read_2gb_optimized};
    if hasEzc3d
        readerNames{end+1} = 'ezc3dRead';
        readerFns{end+1} = @(fn, ~) ezc3dRead(fn);
    end

    nCases = size(cases, 1);
    nReaders = numel(readerFns);
    timeMs = zeros(nCases, nReaders);
    mbPerSec = zeros(nCases, nReaders);
    sizesMB = zeros(nCases, 1);

    fprintf('Running C3D Benchmark (%d timed runs per case, warm-up enabled)...\n\n', nRepeats);

    for c = 1:nCases
        caseName = cases{c, 1};
        cfg = cases{c, 2};

        randn('seed', 100 + c); %#ok<RAND>
        mk = single(randn(cfg.frames, cfg.markers, 3) * 400);
        an = single(randn(cfg.frames * cfg.apf, cfg.analog) * 100);
        if cfg.scale > 0
            mk = round(mk);
            an = round(an);
        end

        tmpFile = [tempname '.c3d'];
        cleanupTmp = onCleanup(@() safeDelete(tmpFile));
        write_synthetic_c3d(tmpFile, mk, an, struct( ...
            'frameRate', 100, 'analogPerFrame', cfg.apf, 'scale', cfg.scale));

        info = dir(tmpFile);
        sizeMB = info.bytes / (1024^2);
        sizesMB(c) = sizeMB;

        for r = 1:nReaders
            % Warm-up
            readerFns{r}(tmpFile, false);

            runs = zeros(1, nRepeats);
            for rep = 1:nRepeats
                t0 = tic;
                readerFns{r}(tmpFile, false);
                runs(rep) = toc(t0);
            end
            medSec = median(runs);
            timeMs(c, r) = medSec * 1000;
            mbPerSec(c, r) = sizeMB / medSec;
        end

        clear cleanupTmp;
    end

    % Print Markdown table
    fprintf('| Dataset | Size (MB) | Reader | Median Time (ms) | Throughput (MB/s) | Speedup vs Naive |\n');
    fprintf('|---|---:|---|---:|---:|---:|\n');
    for c = 1:nCases
        baseT = timeMs(c, 1);
        for r = 1:nReaders
            fprintf('| %s | %.2f | `%s` | %.2f | %.2f | %.1fx |\n', ...
                cases{c, 1}, sizesMB(c), readerNames{r}, timeMs(c, r), mbPerSec(c, r), baseT / timeMs(c, r));
        end
    end

    % Plot grouped bar chart of throughput (MB/s) if graphics backend supports offscreen export
    if doPlot
        try
            fig = figure('Visible', 'off', 'Position', [100, 100, 1140, 520], 'Color', 'w');
            bar(mbPerSec);
            set(gca, 'XTickLabel', {'Small Float', 'Medium Float', 'Medium Int16', 'Large Float'});
            ylabel('Throughput (MB/s)');
            title('C3D Binary Reader Throughput Benchmark (Higher is Better)');
            legend(strrep(readerNames, '_', '\_'), 'Location', 'northwest');
            grid on;

            outImg = fullfile(docsDir, 'benchmark_c3d.png');
            saveFigurePng(fig, outImg);
            close(fig);
            fprintf('\nBenchmark figure exported: %s\n', outImg);
        catch err
            fprintf('\nNote: Skipping PNG export in headless environment (%s).\n', err.message);
        end
    end

    results = struct('cases', {cases(:, 1)}, 'sizesMB', sizesMB, ...
        'readers', {readerNames}, 'timeMs', timeMs, 'mbPerSec', mbPerSec);
end

function data = c3d_read_naive_baseline(filename, ~)
%C3D_READ_NAIVE_BASELINE Unvectorized per-marker, per-channel reference loop.
    fid = fopen(filename, 'r', 'l');
    cleanupObj = onCleanup(@() closeIfOpen(fid)); %#ok<NASGU>
    fseek(fid, 2, 'bof');
    nMarkers = double(fread(fid, 1, 'uint16'));
    nAnalogSamples = double(fread(fid, 1, 'uint16'));
    startFrame = double(fread(fid, 1, 'uint16'));
    endFrame = double(fread(fid, 1, 'uint16'));
    fread(fid, 1, 'uint16');
    scale = double(fread(fid, 1, 'float32'));
    dataStart = double(fread(fid, 1, 'uint16'));
    analogPerFrame = double(fread(fid, 1, 'uint16'));
    nFrames = endFrame - startFrame + 1;
    nAnalogChannels = nAnalogSamples / max(analogPerFrame, 1);

    data.markers = zeros(nFrames, nMarkers, 3, 'single');
    data.analog = zeros(nFrames * analogPerFrame, nAnalogChannels, 'single');

    fseek(fid, (dataStart - 1) * 512, 'bof');
    for i = 1:nFrames
        for j = 1:nMarkers
            if scale < 0
                data.markers(i, j, :) = fread(fid, 3, 'float32');
                fread(fid, 1, 'float32');
            else
                data.markers(i, j, :) = single(fread(fid, 3, 'int16')) * single(scale);
                fread(fid, 1, 'int16');
            end
        end
        for s = 1:analogPerFrame
            idx = (i - 1) * analogPerFrame + s;
            for ch = 1:nAnalogChannels
                if scale < 0
                    data.analog(idx, ch) = fread(fid, 1, 'float32');
                else
                    data.analog(idx, ch) = fread(fid, 1, 'int16');
                end
            end
        end
    end
end

function safeDelete(fpath)
    if exist(fpath, 'file'), delete(fpath); end
end

function closeIfOpen(fid)
    if fid ~= -1 && ~isempty(fopen(fid)), fclose(fid); end
end

function saveFigurePng(fig, outPath)
    if exist('exportgraphics', 'file')
        exportgraphics(fig, outPath, 'Resolution', 150);
    else
        set(fig, 'PaperPositionMode', 'auto');
        print(fig, outPath, '-dpng', '-r150');
    end
end
