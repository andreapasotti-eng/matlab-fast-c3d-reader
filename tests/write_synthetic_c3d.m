function write_synthetic_c3d(filename, markers, analog, opts)
%WRITE_SYNTHETIC_C3D Write a valid binary C3D file from synthetic arrays (for testing).
%   WRITE_SYNTHETIC_C3D(FILENAME, MARKERS, ANALOG, OPTS) writes a standard Intel
%   little-endian C3D file supporting Float (opts.scale < 0) and Int16 (opts.scale > 0),
%   markers-only, and analog-only configurations.
%
%   Inputs:
%     markers : [nFrames x nMarkers x 3] numeric array (empty if nMarkers == 0).
%               Use NaN rows to encode occluded/missing markers.
%     analog  : [(nFrames * analogPerFrame) x nAnalogChannels] numeric array (or empty).
%     opts    : struct with optional fields:
%               .frameRate (default 100), .analogPerFrame (default 10),
%               .scale (default -0.1), .startFrame (default 1),
%               .cameraInfo (nFrames x nMarkers uint8), .residualError (nFrames x nMarkers).

    if nargin < 4, opts = struct(); end
    if ~isfield(opts, 'frameRate'), opts.frameRate = 100; end
    if ~isfield(opts, 'analogPerFrame'), opts.analogPerFrame = 10; end
    if ~isfield(opts, 'scale'), opts.scale = -0.1; end
    if ~isfield(opts, 'startFrame'), opts.startFrame = 1; end

    if isempty(markers)
        nMarkers = 0;
        if ~isempty(analog)
            nFrames = size(analog, 1) / opts.analogPerFrame;
        else
            error('write_synthetic_c3d:Empty', 'Both markers and analog are empty.');
        end
    else
        [nFrames, nMarkers, nCoords] = size(markers);
        if nCoords ~= 3
            error('write_synthetic_c3d:Shape', 'markers must be [nFrames x nMarkers x 3].');
        end
    end

    if isempty(analog)
        nAnalogChannels = 0;
        analogPerFrame = 0;
    else
        nAnalogChannels = size(analog, 2);
        analogPerFrame = opts.analogPerFrame;
        if size(analog, 1) ~= nFrames * analogPerFrame
            error('write_synthetic_c3d:AnalogLength', ...
                'analog row count (%d) must equal nFrames * analogPerFrame (%d).', ...
                size(analog, 1), nFrames * analogPerFrame);
        end
    end

    if isfield(opts, 'cameraInfo')
        cameraInfo = uint8(opts.cameraInfo);
    else
        cameraInfo = uint8(repmat(15, nFrames, max(nMarkers, 0))); % 4 cameras visible mask
    end
    if isfield(opts, 'residualError')
        residualError = double(opts.residualError);
    else
        residualError = repmat(abs(opts.scale) * 2, nFrames, max(nMarkers, 0));
    end

    endFrame = opts.startFrame + nFrames - 1;
    nAnalogSamplesPerFrame = nAnalogChannels * analogPerFrame;
    firstParamBlock = 2;
    dataStartBlock = 3;

    fid = fopen(filename, 'w', 'l');
    if fid == -1
        error('write_synthetic_c3d:OpenError', 'Cannot create file: %s', filename);
    end
    cleanupObj = onCleanup(@() closeIfOpen(fid)); %#ok<NASGU>

    % --- Record 1: 512-byte Header ---
    headerBytes = zeros(512, 1, 'uint8');
    fwrite(fid, headerBytes, 'uint8');
    fseek(fid, 0, 'bof');

    fwrite(fid, uint8(firstParamBlock), 'uint8');
    fwrite(fid, uint8(80), 'uint8'); % C3D magic key
    fwrite(fid, uint16(nMarkers), 'uint16');
    fwrite(fid, uint16(nAnalogSamplesPerFrame), 'uint16');
    fwrite(fid, uint16(opts.startFrame), 'uint16');
    fwrite(fid, uint16(endFrame), 'uint16');
    fwrite(fid, uint16(10), 'uint16'); % MaxInterpolationGap
    fwrite(fid, single(opts.scale), 'float32');
    fwrite(fid, uint16(dataStartBlock), 'uint16');
    fwrite(fid, uint16(analogPerFrame), 'uint16');
    fwrite(fid, single(opts.frameRate), 'float32');

    % --- Record 2: Minimal 512-byte Parameter Block (Intel processor type = 84) ---
    fseek(fid, 512, 'bof');
    paramBlock = zeros(512, 1, 'uint8');
    paramBlock(1) = 1;
    paramBlock(2) = 80;
    paramBlock(3) = 1;  % parameter blocks count
    paramBlock(4) = 84; % Intel little-endian (proctype = 84 - 83 = 1)
    fwrite(fid, paramBlock, 'uint8');

    % --- Record 3+: Data Section ---
    fseek(fid, (dataStartBlock - 1) * 512, 'bof');
    scaleAbs = abs(opts.scale);

    for i = 1:nFrames
        if nMarkers > 0
            coords = squeeze(markers(i, :, :));
            if nMarkers == 1
                coords = coords(:)';
            end
            nanMask = any(isnan(coords), 2);

            if opts.scale < 0
                block = zeros(4, nMarkers, 'single');
                coordsClean = coords;
                coordsClean(nanMask, :) = 0;
                block(1:3, :) = single(coordsClean');

                resSteps = round(residualError(i, :) ./ scaleAbs);
                packed = double(cameraInfo(i, :)) * 256 + resSteps;
                packed(nanMask) = -1;
                block(4, :) = single(packed);
                fwrite(fid, block, 'float32');
            else
                block = zeros(4, nMarkers, 'int16');
                coordsClean = coords;
                coordsClean(nanMask, :) = 0;
                block(1:3, :) = int16(round(coordsClean' / opts.scale));

                resByte = int8(round(residualError(i, :) ./ scaleAbs));
                resByte(nanMask) = int8(-1);
                camU16 = uint16(cameraInfo(i, :));
                resU16 = uint16(typecast(resByte, 'uint8'));
                w4 = bitshift(camU16, 8) + resU16;
                block(4, :) = typecast(w4, 'int16');
                fwrite(fid, block, 'int16');
            end
        end

        if nAnalogChannels > 0
            idxStart = (i - 1) * analogPerFrame + 1;
            idxEnd = i * analogPerFrame;
            aBlock = analog(idxStart:idxEnd, :)'; % [nAnalogChannels x analogPerFrame]
            if opts.scale < 0
                fwrite(fid, single(aBlock), 'float32');
            else
                fwrite(fid, int16(round(aBlock)), 'int16');
            end
        end
    end
end

function closeIfOpen(fid)
    if fid ~= -1 && ~isempty(fopen(fid))
        fclose(fid);
    end
end
